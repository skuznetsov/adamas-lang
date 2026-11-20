require "set"
require "../frontend/ast"
require "../frontend/lexer"
require "../frontend/parser"
require "./symbol"
require "./symbol_table"
require "./diagnostic"
require "./macro_value"

module Adamas
  module Compiler
    module Semantic
      # A failed command is an evaluation error, never an ordinary string fallback.
      class MacroEvaluationError < Exception
      end

      class MacroCommandError < MacroEvaluationError
      end

      # Small JSONL writer for macro-expansion diagnostics.
      #
      # Keep this local and scalar-only: using Hash#to_json here pulls generic
      # JSON container serialization into the compiler's own bootstrap demand
      # graph even when the diagnostic branch is runtime-disabled.
      module MacroDiagJson
        def self.write_string(io : IO, value : String) : Nil
          io << '"'
          value.each_byte do |byte|
            case byte
            when 34 # "
              io << "\\\""
            when 92 # \
              io << "\\\\"
            when 8
              io << "\\b"
            when 12
              io << "\\f"
            when 10
              io << "\\n"
            when 13
              io << "\\r"
            when 9
              io << "\\t"
            else
              if byte < 0x20
                hex = byte.to_s(16)
                io << "\\u00"
                io << '0' if hex.bytesize == 1
                io << hex
              else
                io.write_byte(byte)
              end
            end
          end
          io << '"'
        end

        def self.write_sep(io : IO, first : Bool) : Nil
          io << ',' unless first
        end

        def self.write_string_field(io : IO, key : String, value : String, first : Bool = false) : Nil
          write_sep(io, first)
          write_string(io, key)
          io << ':'
          write_string(io, value)
        end

        def self.write_int_field(io : IO, key : String, value : Int, first : Bool = false) : Nil
          write_sep(io, first)
          write_string(io, key)
          io << ':' << value
        end

        def self.write_float_field(io : IO, key : String, value : Float64, first : Bool = false) : Nil
          write_sep(io, first)
          write_string(io, key)
          io << ':' << value
        end
      end

      # :nodoc:
      # Env ADAMAS_MACRO_BODY_OUTPUT_STATS_DUMP=1: one JSON object per macro body key at process exit
      # (global aggregate across all MacroExpander instances). Sorted by cumulative_bytes desc, then key fields.
      # Does not change compilation; use with stderr redirect for clean JSONL. Complements threshold logging
      # from ADAMAS_MACRO_BODY_OUTPUT_STATS=1.
      module MacroBodyOutputStatsDump
        @@mutex = Mutex.new
        @@rows = {} of String => Row
        @@at_exit_registered = false

        private record Row,
          macro_file : String,
          body_id : Int32,
          span_start : Int32,
          span_end : Int32,
          pieces_count : Int32,
          call_count : Int64,
          cumulative_bytes : Int64,
          single_bytes_max : Int64,
          single_bytes_last : Int64

        def self.enabled? : Bool
          ENV["ADAMAS_MACRO_BODY_OUTPUT_STATS_DUMP"]? == "1"
        end

        def self.ensure_at_exit : Nil
          return unless enabled?
          return if @@at_exit_registered
          @@at_exit_registered = true
          at_exit { flush }
        end

        def self.record(macro_file : String, body_id : Frontend::ExprId, span : Frontend::Span, pieces_count : Int32, output_bytes : Int64) : Nil
          ensure_at_exit
          key = "#{macro_file}\t#{body_id.index}\t#{span.start_line}\t#{span.end_line}\t#{pieces_count}"
          @@mutex.synchronize do
            if existing = @@rows[key]?
              ncalls = existing.call_count + 1
              cum = existing.cumulative_bytes + output_bytes
              mx = existing.single_bytes_max >= output_bytes ? existing.single_bytes_max : output_bytes
              @@rows[key] = Row.new(macro_file, body_id.index, span.start_line, span.end_line, pieces_count,
                ncalls, cum, mx, output_bytes)
            else
              @@rows[key] = Row.new(macro_file, body_id.index, span.start_line, span.end_line, pieces_count,
                1_i64, output_bytes, output_bytes, output_bytes)
            end
          end
        end

        def self.flush : Nil
          return unless enabled?
          @@mutex.synchronize do
            return if @@rows.empty?
            rows = @@rows.values.to_a
            @@rows.clear
            rows.sort! do |a, b|
              cmp = b.cumulative_bytes <=> a.cumulative_bytes
              if cmp != 0
                cmp
              else
                row_tie(a) <=> row_tie(b)
              end
            end
            rows.each do |r|
              avg = r.cumulative_bytes.to_f / r.call_count.to_f
              STDERR.puts(String.build do |io|
                io << '{'
                MacroDiagJson.write_string_field(io, "macro_file", r.macro_file, first: true)
                MacroDiagJson.write_int_field(io, "body_id", r.body_id)
                MacroDiagJson.write_int_field(io, "span_start_line", r.span_start)
                MacroDiagJson.write_int_field(io, "span_end_line", r.span_end)
                MacroDiagJson.write_int_field(io, "pieces_count", r.pieces_count)
                MacroDiagJson.write_int_field(io, "call_count", r.call_count)
                MacroDiagJson.write_int_field(io, "cumulative_bytes", r.cumulative_bytes)
                MacroDiagJson.write_int_field(io, "single_bytes_max", r.single_bytes_max)
                MacroDiagJson.write_int_field(io, "single_bytes_last", r.single_bytes_last)
                MacroDiagJson.write_float_field(io, "avg_bytes", avg)
                io << '}'
              end)
            end
          end
        end

        private def self.row_tie(r : Row) : Tuple(String, Int32, Int32, Int32, Int32)
          {r.macro_file, r.body_id, r.span_start, r.span_end, r.pieces_count}
        end
      end

      # Phase 87B-4A: General Macro Expansion Engine (with Control Flow + Range Iteration)
      #
      # SCOPE (Phase 87B-2 + 87B-3 + 87B-4A):
      # ✅ Macro call detection (method call → macro resolution)
      # ✅ Basic {{ expr }} evaluation (literals, constants, identifiers)
      # ✅ Simple parameter substitution
      # ✅ Recursion depth limit (100)
      # ✅ {% if %} / {% elsif %} / {% else %} control flow
      # ✅ {% for %} iteration (ArrayLiteral + Range)
      # ✅ Range iteration (1..10, 1...10) with integer bounds
      # ✅ Range size limit (max 10000 elements)
      # ✅ Crystal truthiness (false/nil falsy, everything else truthy)
      # ✅ Nested control flow with depth tracking
      #
      # OUT OF SCOPE (Future Phases):
      # ❌ TypeNode reflection → Phase 87B-4B+
      # ❌ Macro methods (.stringify, .id) → Phase 87B-6
      class MacroExpander
        alias Program = Frontend::Program
        alias TypedNode = Frontend::TypedNode
        alias ExprId = Frontend::ExprId
        alias MacroPiece = Frontend::MacroPiece

        # Maximum macro expansion depth (prevents infinite recursion)
        MAX_DEPTH = 100

        # Maximum range size in for loops (Phase 87B-4A: prevent compilation DOS)
        MAX_RANGE_SIZE = 10000

        getter diagnostics : Array(Diagnostic)
        getter last_output : String? = nil

        # Env ADAMAS_MACRO_BODY_OUTPUT_STATS=1: log macro bodies whose expansion output is huge
        # (single expansion or cumulative per span/piece-count key). For hunting String::Builder runaway.
        # Each line includes macro_file=... (path passed as macro_source_path from AstToHir / CLI).
        # call_count is expansions of the same macro body key (span + pieces + body_id); compare across V2 vs baseline runs.
        # Env ADAMAS_MACRO_BODY_OUTPUT_STATS_DUMP=1: end-of-process JSONL dump of all keys (see MacroBodyOutputStatsDump).
        # Env ADAMAS_MACRO_BODY_GIANT_DIAG=1: immediate JSON line to stderr when single or cumulative
        # expansion size crosses ADAMAS_MACRO_BODY_GIANT_SINGLE_BYTES (default 500_000) or
        # ADAMAS_MACRO_BODY_GIANT_CUMULATIVE_BYTES (default 1_000_000). Diagnostic only — does not truncate output.
        @macro_body_output_stats : Bool
        @macro_body_stat_single_threshold : Int64
        @macro_body_stat_cumulative_threshold : Int64
        @macro_body_cumulative_bytes : Hash(String, Int64)
        @macro_body_call_count : Hash(String, Int32)
        @macro_body_giant_diag : Bool
        @macro_body_giant_single_bytes : Int64
        @macro_body_giant_cumulative_bytes : Int64

        # Supplied by HIR so block ExprIds are interpreted in their caller arena.
        @block_value_provider : Proc(ExprId, MacroValue?)?
        # Supplied by HIR and bound to this expander's exact AST arena. This is
        # intentionally distinct from block-body and macro-definition sources.
        @node_source_provider : Proc(ExprId, String?)?
        @node_source_provider_arena : Frontend::ArenaLike?

        def initialize(
          @program : Program,
          @arena : Frontend::ArenaLike,
          flags : Set(String)? = nil,
          *,
          symbol_table : SymbolTable? = nil,
          recovery_mode : Bool = false,
          source_provider : Proc(ExprId, String?)? = nil,
          block_value_provider : Proc(ExprId, MacroValue?)? = nil,
          node_source_provider : Proc(ExprId, String?)? = nil,
          macro_source : String? = nil,
          macro_source_path : String? = nil,
          source_sink : Proc(String, Nil)? = nil,
          generated_sources : Hash(Int32, String)? = nil,
          type_value_resolver : Proc(String, MacroValue?)? = nil,
          constant_value_resolver : Proc(String, MacroValue?)? = nil,
          type_relation_resolver : Proc(String, String, Bool)? = nil
        )
          @diagnostics = [] of Diagnostic
          @depth = 0
          @macro_var_counter = 0
          @flags = flags || Set(String).new
          @symbol_table = symbol_table
          @recovery_mode = recovery_mode
          @source_provider = source_provider
          @block_value_provider = block_value_provider
          @node_source_provider = node_source_provider
          @node_source_provider_arena = node_source_provider.nil? ? nil : @arena
          @macro_source = macro_source
          @macro_source_path = macro_source_path
          @macro_source_provider = nil.as(Proc(Frontend::ExprId, String?)?)
          @source_sink = source_sink
          # ExprIds belong to one arena. HIR shares this table across fresh
          # expanders for that arena; offsets alone never identify a buffer.
          @generated_sources = generated_sources || {} of Int32 => String
          @type_value_resolver = type_value_resolver
          @constant_value_resolver = constant_value_resolver
          @type_relation_resolver = type_relation_resolver
          @string_pool = @program.string_pool
          @macro_body_output_stats = ENV["ADAMAS_MACRO_BODY_OUTPUT_STATS"]? == "1"
          @macro_body_stat_single_threshold = ENV["ADAMAS_MACRO_BODY_STAT_THRESHOLD"]?.try(&.to_i64?) || 100_000_i64
          @macro_body_stat_cumulative_threshold = ENV["ADAMAS_MACRO_BODY_STAT_CUMULATIVE"]?.try(&.to_i64?) || 1_000_000_i64
          @macro_body_cumulative_bytes = {} of String => Int64
          @macro_body_call_count = {} of String => Int32
          @macro_body_giant_diag = ENV["ADAMAS_MACRO_BODY_GIANT_DIAG"]? == "1"
          @macro_body_giant_single_bytes = ENV["ADAMAS_MACRO_BODY_GIANT_SINGLE_BYTES"]?.try(&.to_i64?) || 500_000_i64
          @macro_body_giant_cumulative_bytes = ENV["ADAMAS_MACRO_BODY_GIANT_CUMULATIVE_BYTES"]?.try(&.to_i64?) || 1_000_000_i64
          MacroBodyOutputStatsDump.ensure_at_exit if MacroBodyOutputStatsDump.enabled?
        end

        # Expansion context for macro evaluation
        class Context
          getter variables : Hash(String, MacroValue)
          getter macro_vars : Hash(String, String)
          # Optional owner type for @type reflection macros
          getter owner_type : ClassSymbol?
          getter depth : Int32
          getter flags : Set(String)
          getter block_id : ExprId?
          getter scope : SymbolTable?
          getter? preserve_unresolved_expressions : Bool

          def initialize(
            @variables = {} of String => MacroValue,
            @macro_vars = {} of String => String,
            @owner_type : ClassSymbol? = nil,
            @depth = 0,
            @flags = Set(String).new,
            @block_id : ExprId? = nil,
            @scope : SymbolTable? = nil,
            @preserve_unresolved_expressions : Bool = false,
          )
          end

          def with_depth(new_depth : Int32) : Context
            Context.new(@variables, @macro_vars, @owner_type, new_depth, @flags, @block_id, @scope, @preserve_unresolved_expressions)
          end

          def with_variable(name : String, value : MacroValue) : Context
            new_vars = @variables.dup
            new_vars[name] = value
            Context.new(new_vars, @macro_vars, @owner_type, @depth, @flags, @block_id, @scope, @preserve_unresolved_expressions)
          end

          def with_for_entry(names : Array(String), entry : MacroForEntry, index : Int32) : Context
            new_vars = @variables.dup
            entry.bind(new_vars, names, index)
            Context.new(new_vars, @macro_vars, @owner_type, @depth, @flags, @block_id, @scope, @preserve_unresolved_expressions)
          end

          def with_owner_type(owner : ClassSymbol?) : Context
            Context.new(@variables, @macro_vars, owner, @depth, @flags, @block_id, @scope, @preserve_unresolved_expressions)
          end

          def with_block(block_id : ExprId?) : Context
            Context.new(@variables, @macro_vars, @owner_type, @depth, @flags, block_id, @scope, @preserve_unresolved_expressions)
          end

          def set_macro_var(name : String, value : String)
            @macro_vars[name] = value
          end

          def macro_var(name : String) : String?
            @macro_vars[name]?
          end

          def flag?(name : String) : Bool
            @flags.includes?(name)
          end

          # Get variable as string (for backwards compat in some places)
          def variable_string(name : String) : String
            if v = @variables[name]?
              v.to_macro_output
            else
              ""
            end
          end
        end

        # Main expansion entry point
        #
        # Takes a MacroSymbol and arguments, returns expanded AST node.
        # Optional owner_type is the class in which the macro is expanded and
        # is used to support @type.* reflection macros.
        # Set a callback to resolve per-node source text (for multi-file aggregates).
        # When set, expand() uses this to find the macro definition's source.
        def macro_source_provider=(provider : Proc(Frontend::ExprId, String?)?)
          @macro_source_provider = provider
        end

        def expand(
          macro_symbol : MacroSymbol,
          args : Array(ExprId),
          owner_type : ClassSymbol? = nil,
          *,
          named_args : Array(Frontend::NamedArgument)? = nil,
          block_id : ExprId? = nil,
          preserve_unresolved_expressions : Bool = false
        ) : ExprId
          # Clear diagnostics from previous expansions
          @diagnostics.clear
          @last_output = nil

          # Resolve caller block AST exactly once in its owning arena. A missing
          # provider or unresolved BlockNode is an expansion error, never a
          # fabricated truthy value.
          resolved_block_value = nil.as(MacroValue?)
          if call_block_id = block_id
            provider = @block_value_provider
            unless provider
              emit_error("Macro block AST is unavailable in this expansion context", call_block_id)
              return ExprId.new(-1)
            end
            block_value = provider.call(call_block_id)
            unless block_value
              emit_error("Macro block AST is unavailable in this expansion context", call_block_id)
              return ExprId.new(-1)
            end
            resolved_block_value = block_value
          end

          # Check recursion depth
          if @depth >= MAX_DEPTH
            emit_error("Macro recursion depth exceeded (#{MAX_DEPTH})")
            return ExprId.new(-1)
          end

          @depth += 1
          # For multi-file aggregates: temporarily set @macro_source to the
          # defining file's source so span-based text extraction works correctly.
          saved_macro_source = @macro_source
          if generated_source = @generated_sources[macro_symbol.body.index]? ||
                                @generated_sources[macro_symbol.node_id.index]?
            @macro_source = generated_source
          elsif provider = @macro_source_provider
            if resolved_source = provider.call(macro_symbol.node_id)
              @macro_source = resolved_source
            end
          end
          @macro_source ||= resolve_macro_source(macro_symbol)
          begin
            # Bind parameters to arguments
            context = build_context(macro_symbol, args, owner_type, named_args, block_id, preserve_unresolved_expressions, resolved_block_value)

            # Evaluate macro body
            output = evaluate_macro_body(macro_symbol.body, context)
            @last_output = output
            if (match = ENV["DEBUG_MACRO_OUTPUT_MATCH"]?) && output.includes?(match)
              STDERR.puts "[MACRO_OUTPUT_MATCH] name=#{macro_symbol.name} match=#{match.inspect} bytes=#{output.bytesize}"
              output.each_line do |line|
                next unless line.includes?(match)
                STDERR.puts "[MACRO_OUTPUT_LINE] #{line.rstrip}"
              end
            end

            # Parse result back to AST
            reparse(output, macro_symbol.node_id)
          ensure
            @depth -= 1
            @macro_source = saved_macro_source
          end
        end

        # Expand a standalone MacroLiteral with a provided variable context.
        # Returns the expanded text (no AST reparse).
        def expand_literal(body_id : ExprId, *, variables : Hash(String, MacroValue), owner_type : ClassSymbol? = nil) : String
          @diagnostics.clear
          @last_output = nil

          if @depth >= MAX_DEPTH
            emit_error("Macro recursion depth exceeded (#{MAX_DEPTH})")
            return ""
          end

          @depth += 1
          begin
            context = Context.new(variables, {} of String => String, owner_type, @depth, @flags, nil)
            output = evaluate_macro_body(body_id, context)
            @last_output = output
            if (match = ENV["DEBUG_MACRO_OUTPUT_MATCH"]?) && output.includes?(match)
              STDERR.puts "[MACRO_OUTPUT_MATCH] literal match=#{match.inspect} bytes=#{output.bytesize}"
              output.each_line do |line|
                next unless line.includes?(match)
                STDERR.puts "[MACRO_OUTPUT_LINE] #{line.rstrip}"
              end
            end
            output
          ensure
            @depth -= 1
          end
        end

        # Expand a standalone macro expression with a provided variable context.
        # Returns the expanded text (no AST reparse).
        def expand_expression(expr_id : ExprId, *, variables : Hash(String, MacroValue), owner_type : ClassSymbol? = nil) : String
          @diagnostics.clear
          @last_output = nil

          if @depth >= MAX_DEPTH
            emit_error("Macro recursion depth exceeded (#{MAX_DEPTH})")
            return ""
          end

          @depth += 1
          begin
            context = Context.new(variables, {} of String => String, owner_type, @depth, @flags, nil)
            output = evaluate_expression(expr_id, context)
            @last_output = output
            output
          ensure
            @depth -= 1
          end
        end

        # Evaluate a `{% for %}` iterable expression (e.g. `@type.instance_vars`,
        # `@type.methods`) into concrete MacroValues, resolving type-reflection
        # against the given owner_type. The HIR lowering path reimplements iterable
        # resolution for literal forms (array/hash/range) but cannot evaluate the
        # reflection forms, so it delegates here. Returns nil when the expression is
        # not a recognizable macro iterable so callers can fall back; any diagnostics
        # produced by a fallback miss are rolled back to avoid spurious errors.
        def evaluate_for_iterable(
          expr_id : ExprId,
          *,
          variables : Hash(String, MacroValue),
          owner_type : ClassSymbol? = nil,
          scope : SymbolTable? = nil,
        ) : Array(MacroValue)?
          return nil if @depth >= MAX_DEPTH

          diag_mark = @diagnostics.size
          @depth += 1
          begin
            context = Context.new(variables, {} of String => String, owner_type, @depth, @flags, nil, scope)
            result = evaluate_iterable_to_macro_values(expr_id, context)
            if result.nil?
              # Roll back diagnostics emitted by an unhandled iterable so the caller's
              # silent fallback behavior is preserved.
              while @diagnostics.size > diag_mark
                @diagnostics.pop
              end
            end
            result
          ensure
            @depth -= 1
          end
        end

        # Evaluate a `{% if %}` condition to its truthiness with the full macro
        # interpreter (structural `==`, kind-aware numbers, short-circuit
        # `&&`/`||`, literal method calls). The HIR lowering path keeps its own
        # evaluator for type-parameter and flag conditions and delegates
        # literal-only conditions here. Returns nil (diagnostics rolled back) when
        # the interpreter reported an error while evaluating the expression.
        def evaluate_condition_truthiness(
          expr_id : ExprId,
          *,
          variables : Hash(String, MacroValue),
          owner_type : ClassSymbol? = nil,
        ) : Bool?
          evaluate_value(expr_id, variables: variables, owner_type: owner_type).try(&.truthy?)
        end

        # Evaluates an expression as a macro value; nil when evaluation
        # reported a diagnostic (the expression is not a macro value).
        def evaluate_value(
          expr_id : ExprId,
          *,
          variables : Hash(String, MacroValue),
          owner_type : ClassSymbol? = nil,
        ) : MacroValue?
          return nil if @depth >= MAX_DEPTH

          diag_mark = @diagnostics.size
          @depth += 1
          begin
            context = Context.new(variables, {} of String => String, owner_type, @depth, @flags, nil)
            value = evaluate_to_macro_value(expr_id, context)
            if @diagnostics.size > diag_mark
              while @diagnostics.size > diag_mark
                @diagnostics.pop
              end
              return nil
            end
            value
          ensure
            @depth -= 1
          end
        end

        # Crystal returns the syntax of a constant initializer to macros. A
        # collection's elements are syntax too, even when they are calls.
        def literal_source_value(expr_id : ExprId) : MacroValue
          expr_to_macro_value(expr_id, resolve_names: false)
        end

        # Expand a top-level macro control-flow node and reparse the result into AST.
        # Supports MacroLiteralNode, MacroIfNode, and MacroForNode.
        def expand_top_level(node_id : ExprId, *, variables : Hash(String, MacroValue) = {} of String => MacroValue, owner_type : ClassSymbol? = nil, scope : SymbolTable? = nil) : ExprId
          @diagnostics.clear
          @last_output = nil

          if @depth >= MAX_DEPTH
            emit_error("Macro recursion depth exceeded (#{MAX_DEPTH})", node_id)
            return ExprId.new(-1)
          end

          @depth += 1
          begin
            context = Context.new(variables, {} of String => String, owner_type, @depth, @flags, nil, scope)
            output = expand_top_level_node(node_id, context)
            @last_output = output
            if (match = ENV["DEBUG_MACRO_OUTPUT_MATCH"]?) && output.includes?(match)
              STDERR.puts "[MACRO_OUTPUT_MATCH] top_level match=#{match.inspect} bytes=#{output.bytesize}"
              STDERR.puts "[MACRO_OUTPUT_FULL] #{output.inspect}"
              output.each_line do |line|
                next unless line.includes?(match)
                STDERR.puts "[MACRO_OUTPUT_LINE] #{line.rstrip}"
              end
            end
            return ExprId.new(-1) if output.strip.empty?
            reparse(output, node_id)
          ensure
            @depth -= 1
          end
        end

        def expand_top_level_text(node_id : ExprId, *, variables : Hash(String, MacroValue) = {} of String => MacroValue, owner_type : ClassSymbol? = nil, scope : SymbolTable? = nil) : String
          debug_top_level = !!ENV["DEBUG_MACRO_TOPLEVEL_PHASE"]?
          STDERR.puts "[MACRO_TOPLEVEL] phase=enter node=#{node_id.index}" if debug_top_level
          @diagnostics.clear
          @last_output = nil
          STDERR.puts "[MACRO_TOPLEVEL] phase=after_reset depth=#{@depth}" if debug_top_level

          if @depth >= MAX_DEPTH
            emit_error("Macro recursion depth exceeded (#{MAX_DEPTH})", node_id)
            return ""
          end

          @depth += 1
          STDERR.puts "[MACRO_TOPLEVEL] phase=after_depth_inc depth=#{@depth}" if debug_top_level
          begin
            context = Context.new(variables, {} of String => String, owner_type, @depth, @flags, nil, scope)
            STDERR.puts "[MACRO_TOPLEVEL] phase=after_context owner=#{owner_type ? 1 : 0} scope=#{scope ? 1 : 0}" if debug_top_level
            output = expand_top_level_node(node_id, context)
            STDERR.puts "[MACRO_TOPLEVEL] phase=after_expand_node bytes=#{output.bytesize}" if debug_top_level
            @last_output = output
            if (match = ENV["DEBUG_MACRO_OUTPUT_MATCH"]?) && output.includes?(match)
              STDERR.puts "[MACRO_OUTPUT_MATCH] top_level_text match=#{match.inspect} bytes=#{output.bytesize}"
              STDERR.puts "[MACRO_OUTPUT_FULL] #{output.inspect}"
              output.each_line do |line|
                next unless line.includes?(match)
                STDERR.puts "[MACRO_OUTPUT_LINE] #{line.rstrip}"
              end
            end
            output
          ensure
            @depth -= 1
            STDERR.puts "[MACRO_TOPLEVEL] phase=ensure depth=#{@depth}" if debug_top_level
          end
        end

        def reparse_output(output : String, location : ExprId) : ExprId
          reparse(output, location)
        end

        private def build_context(
          macro_symbol : MacroSymbol,
          args : Array(ExprId),
          owner_type : ClassSymbol?,
          named_args : Array(Frontend::NamedArgument)?,
          block_id : ExprId?,
          preserve_unresolved_expressions : Bool,
          resolved_block_value : MacroValue?
        ) : Context
          variables = {} of String => MacroValue
          param_decls = macro_symbol.param_decls
          params = if param_decls
                     param_decls.map { |param| "#{param.prefix}#{param.name}" }
                   else
                     macro_symbol.params || [] of String
                   end
          named_values = {} of String => MacroValue

          named_args.try do |list|
            list.each do |named_arg|
              named_values[intern_name(named_arg.name)] = expr_to_macro_value(named_arg.value)
            end
          end

          # Bind parameters to arguments (supports *args and **kwargs).
          arg_index = 0
          params.each_with_index do |raw_name, idx|
            # The caller Block AST is bound after ordinary arguments. Its
            # declaration consumes neither a positional argument nor a default.
            next if raw_name.starts_with?('&')
            if raw_name.starts_with?("**")
              name = raw_name[2..]
              variables[name] = MacroNamedTupleValue.new(named_values.dup)
              named_values.clear
              next
            end

            if raw_name.starts_with?("*")
              name = raw_name[1..]
              values = [] of MacroValue
              while arg_index < args.size
                values << expr_to_macro_value(args[arg_index])
                arg_index += 1
              end
              variables[name] = MacroArrayValue.new(values)
              next
            end

            if value = named_values[raw_name]?
              variables[raw_name] = value
              named_values.delete(raw_name)
            elsif arg_index < args.size
              variables[raw_name] = expr_to_macro_value(args[arg_index])
              arg_index += 1
            elsif default_source = param_decls.try(&.[idx]?).try(&.default_source)
              context = Context.new(variables, {} of String => String, owner_type, @depth, @flags, block_id, nil, preserve_unresolved_expressions)
              variables[raw_name] = macro_value_from_default_source(default_source, context, macro_symbol.node_id)
            else
              variables[raw_name] = macro_nil_value
            end
          end

          # Bind the caller-owned Block AST when available. Crystal binds it
          # under the macro's declared &parameter name; keep the legacy `block`
          # key as an alias for existing macro evaluation paths.
          block_value = resolved_block_value || MacroNopValue.new
          # Preserve a regular macro parameter named `block`; only install the
          # compatibility alias when it does not shadow a declared argument.
          variables["block"] = block_value unless variables.has_key?("block")
          params.each do |raw_name|
            if raw_name.starts_with?('&')
              variables[raw_name[1..]] = block_value
            end
          end

          Context.new(variables, {} of String => String, owner_type, @depth, @flags, block_id, nil, preserve_unresolved_expressions)
        end

        private def macro_value_from_default_source(source : String, context : Context, location : ExprId) : MacroValue
          expr_id = reparse(source, location)
          return macro_nil_value if expr_id.invalid?
          evaluate_to_macro_value(expr_id, context)
        end

        private def expand_top_level_node(node_id : ExprId, context : Context) : String
          debug_top_level = !!ENV["DEBUG_MACRO_TOPLEVEL_PHASE"]?
          STDERR.puts "[MACRO_TOPLEVEL_NODE] phase=enter node=#{node_id.index}" if debug_top_level
          node = @arena[node_id]
          STDERR.puts "[MACRO_TOPLEVEL_NODE] phase=after_fetch kind=#{Frontend.node_kind(node).value}" if debug_top_level

          case node
          when Frontend::MacroLiteralNode
            STDERR.puts "[MACRO_TOPLEVEL_NODE] phase=macro_literal pieces=#{node.pieces.size}" if debug_top_level
            if raw_output = expand_raw_textual_top_level_macro(node, context)
              raw_output
            else
              STDERR.puts "[MACRO_TOPLEVEL_NODE] phase=macro_literal before_evaluate" if debug_top_level
              evaluated = evaluate_macro_body(node_id, context)
              STDERR.puts "[MACRO_TOPLEVEL_NODE] phase=macro_literal after_evaluate bytes=#{evaluated.bytesize}" if debug_top_level
              evaluated
            end
          when Frontend::MacroIfNode
            STDERR.puts "[MACRO_TOPLEVEL_NODE] phase=macro_if before_condition" if debug_top_level
            condition_result, body_context = evaluate_condition(node.condition, context)
            STDERR.puts "[MACRO_TOPLEVEL_NODE] phase=macro_if after_condition result=#{condition_result ? 1 : 0}" if debug_top_level
            if condition_result
              expand_top_level_node(node.then_body, body_context)
            elsif else_body = node.else_body
              expand_top_level_node(else_body, context)
            else
              ""
            end
          when Frontend::MacroForNode
            iter_vars = node.iter_vars
            if iter_vars.empty?
              emit_error("Missing loop variable in {% for %} block", node_id)
              return ""
            end

            elem_values = evaluate_iterable_to_macro_values(node.iterable, context)
            return "" unless elem_values

            loop_names = iter_vars.map { |name| intern_name(name) }
            value_var_name = loop_names[0]
            index_var_name = loop_names[1]?

            String.build do |str|
              elem_values.each_with_index do |elem_value, idx|
                if elem_value.is_a?(MacroForEntry)
                  loop_context = context.with_for_entry(loop_names, elem_value, idx)
                elsif index_var_name
                  loop_context = context.with_variable(value_var_name, elem_value)
                  loop_context = loop_context.with_variable(index_var_name, MacroNumberValue.new(idx.to_i64))
                else
                  loop_context = context.with_variable(value_var_name, elem_value)
                end

                str << expand_top_level_node(node.body, loop_context)
              end
            end
          else
            emit_error("Unsupported top-level macro node: #{node.class}", node_id)
            ""
          end
        end

        private def expand_raw_textual_top_level_macro(
          node : Frontend::MacroLiteralNode,
          context : Context
        ) : String?
          debug_top_level = !!ENV["DEBUG_MACRO_TOPLEVEL_PHASE"]?
          STDERR.puts "[MACRO_RAW_TOPLEVEL] phase=enter pieces=#{node.pieces.size}" if debug_top_level
          return nil unless node.pieces.size == 1

          piece = node.pieces.unsafe_fetch(0)
          STDERR.puts "[MACRO_RAW_TOPLEVEL] phase=after_piece kind=#{piece.kind.value}" if debug_top_level
          return nil unless piece.kind.text?

          text = piece.text
          STDERR.puts "[MACRO_RAW_TOPLEVEL] phase=after_text has_text=#{text ? 1 : 0} bytes=#{text ? text.not_nil!.bytesize : 0}" if debug_top_level
          return nil unless text && text.includes?("{%")
          STDERR.puts "[MACRO_RAW_TOPLEVEL] phase=has_control" if debug_top_level

          wrapped = "macro __semantic_wrapped__\n#{text}\nend"
          STDERR.puts "[MACRO_RAW_TOPLEVEL] phase=after_wrap bytes=#{wrapped.bytesize}" if debug_top_level
          lexer = Frontend::Lexer.new(wrapped)
          STDERR.puts "[MACRO_RAW_TOPLEVEL] phase=after_lexer" if debug_top_level
          parser = Frontend::Parser.new(lexer, recovery_mode: @recovery_mode)
          STDERR.puts "[MACRO_RAW_TOPLEVEL] phase=after_parser" if debug_top_level
          program = parser.parse_program
          STDERR.puts "[MACRO_RAW_TOPLEVEL] phase=after_parse diagnostics=#{parser.diagnostics.size}" if debug_top_level
          return nil if parser.diagnostics.any?

          root_id = program.roots.first?
          return nil unless root_id

          macro_def = program.arena[root_id].as?(Frontend::MacroDefNode)
          return nil unless macro_def

          body_id = macro_def.body
          return nil unless body_id

          wrapped_body = program.arena[body_id]
          if wrapped_body.is_a?(Frontend::MacroLiteralNode)
            if wrapped_body.pieces.size == 1 && wrapped_body.pieces.unsafe_fetch(0).kind.text?
              wrapped_text = wrapped_body.pieces.unsafe_fetch(0).text
              return nil if wrapped_text && wrapped_text.includes?("{%")
            end
          end

          expander = MacroExpander.new(
            program,
            program.arena,
            @flags,
            symbol_table: @symbol_table,
            recovery_mode: @recovery_mode,
            source_provider: @source_provider,
            block_value_provider: @block_value_provider,
            node_source_provider: ->(expr_id : ExprId) : String? {
              macro_node_source_slice(expr_id, program.arena, wrapped)
            },
            macro_source: wrapped,
            macro_source_path: @macro_source_path,
            source_sink: @source_sink,
            type_value_resolver: @type_value_resolver,
            constant_value_resolver: @constant_value_resolver,
            type_relation_resolver: @type_relation_resolver
          )
          expander.macro_source_provider = @macro_source_provider
          STDERR.puts "[MACRO_RAW_TOPLEVEL] phase=before_nested_expand" if debug_top_level

          output = expander.expand_top_level_text(
            body_id,
            variables: context.variables,
            owner_type: context.owner_type,
            scope: context.scope
          )
          STDERR.puts "[MACRO_RAW_TOPLEVEL] phase=after_nested_expand bytes=#{output.bytesize}" if debug_top_level
          expander.diagnostics.each { |entry| @diagnostics << entry }
          output
        end

        # Convert expression to string representation (for legacy/simple use)
        private def stringify_expr(expr_id : ExprId) : String
          node = node_for_expr?(expr_id)
          return "" unless node

          case Frontend.node_kind(node)
          when .number?, .string?, .identifier?, .bool?
            Frontend.node_literal_string(node) || ""
          when Frontend::NodeKind::Nil
            "nil"
          else
            # Complex expression - return source representation
            Frontend.node_literal_string(node) || ""
          end
        end

        private def macro_number_value_from_literal(literal : String) : MacroNumberValue
          MacroNumberValue.from_literal(literal) || MacroNumberValue.new(0_i64, literal)
        end

        private def macro_nil_value : MacroNilValue
          MacroNilValue.new
        end

        private def macro_variable_value(name : String, context : Context) : MacroValue?
          if value = context.variables[name]?
            return value
          end

          # A lowercase identifier in an evaluated macro expression is a
          # variable read. Keep unresolved source ASTs on expr_to_macro_value;
          # once evaluation reaches this helper, Crystal rejects an unbound
          # variable rather than treating it as nil or empty text.
          unless constant_like_name?(name)
            raise MacroEvaluationError.new("undefined macro variable '#{name}'")
          end
          nil
        end

        private def node_for_expr?(expr_id : ExprId) : TypedNode?
          return nil if expr_id.null_ptr?
          return nil if expr_id.invalid?
          idx = expr_id.index
          return nil if idx < 0 || idx >= @arena.size
          @arena[expr_id]
        end

        # Convert AST expression to MacroValue (for simple literals only)
        private def expr_to_macro_value(expr_id : ExprId, resolve_names : Bool = true) : MacroValue
          node = node_for_expr?(expr_id)
          return macro_nil_value unless node

          if node.is_a?(Frontend::MacroExpressionNode)
            return expr_to_macro_value(node.expression, resolve_names)
          end

          if node.is_a?(Frontend::GroupingNode)
            return expr_to_macro_value(node.expression, resolve_names)
          end

          case Frontend.node_kind(node)
          when .number?
            literal = Frontend.node_literal_string(node) || "0"
            macro_number_value_from_literal(literal)
          when .string?
            MacroStringValue.new(Frontend.node_literal_string(node) || "")
          when .symbol?
            MacroSymbolValue.from_literal(Frontend.node_literal_string(node) || "")
          when .char?
            MacroCharValue.new(Frontend.node_literal_string(node) || "")
          when .bool?
            literal = Frontend.node_literal_string(node)
            MacroBoolValue.new(literal == "true")
          when Frontend::NodeKind::Nil
            MacroNilLiteralValue.new
          when .identifier?, .constant?
            return macro_node_value(expr_id) unless resolve_names

            # A macro argument is an unevaluated AST node (original Crystal binds
            # the Path itself), so a bare type name must not become a TypeNode:
            # `record ProfStats` inside `module GC` resolved `ProfStats` to
            # `LibGC::ProfStats` and `{{name.id}}` declared `GC::LibGC::ProfStats`.
            name = Frontend.node_literal_string(node) || ""
            resolve_scoped_macro_value(name, Context.new, resolve_types: false) || MacroIdValue.new(name)
          else
            if node.is_a?(Frontend::ArrayLiteralNode)
              MacroArrayValue.new(node.elements.map { |elem_id| expr_to_macro_value(elem_id, resolve_names).as(MacroValue) })
            elsif node.is_a?(Frontend::TupleLiteralNode)
              MacroTupleValue.new(node.elements.map { |elem_id| expr_to_macro_value(elem_id, resolve_names).as(MacroValue) })
            elsif node.is_a?(Frontend::HashLiteralNode)
              MacroHashValue.new(
                node.entries.map do |entry|
                  {
                    expr_to_macro_value(entry.key, resolve_names).as(MacroValue),
                    expr_to_macro_value(entry.value, resolve_names).as(MacroValue),
                  }
                end
              )
            elsif node.is_a?(Frontend::NamedTupleLiteralNode)
              entries = {} of String => MacroValue
              node.entries.each do |entry|
                entries[intern_name(entry.key)] = expr_to_macro_value(entry.value, resolve_names)
              end
              MacroNamedTupleValue.new(entries)
            elsif node.is_a?(Frontend::RangeNode)
              macro_range_value(expr_id)
            elsif node.is_a?(Frontend::TypeDeclarationNode) || node.is_a?(Frontend::AssignNode) || node.is_a?(Frontend::GenericNode)
              macro_node_value(expr_id)
            elsif node.is_a?(Frontend::PathNode)
              return macro_node_value(expr_id) unless resolve_names

              name = path_to_string(node)
              name.empty? ? MacroIdValue.new("") : MacroIdValue.new(name)
            else
              # Preserve structured expressions (calls, casts, member access,
              # builtins, etc.) so macro argument emission can reconstruct
              # their source-like form instead of collapsing to an empty Id.
              macro_node_value(expr_id)
            end
          end
        end

        # Evaluate expression and return MacroValue (supports complex expressions)
        # Used for annotation access: {% if ann = @type.annotation(Foo) %}
        private def evaluate_to_macro_value(expr_id : ExprId, context : Context) : MacroValue
          node = node_for_expr?(expr_id)
          return macro_nil_value unless node
          if node.is_a?(Frontend::SizeofNode) && node.instance
            raise MacroEvaluationError.new("can't execute InstanceSizeOf in a macro")
          end

          # Unwrap MacroExpressionNode
          if node.is_a?(Frontend::MacroExpressionNode)
            return evaluate_to_macro_value(node.expression, context)
          end

          if node.is_a?(Frontend::GroupingNode)
            return evaluate_to_macro_value(node.expression, context)
          end

          if node.is_a?(Frontend::MacroVarNode)
            literal = Frontend.node_literal_string(node)
            if literal && (value = context.macro_var(literal))
              return MacroIdValue.new(value)
            end
            return MacroIdValue.new(literal || "")
          end

          # Original interpreter: `@type` is the current TypeNode. Without this
          # arm a value-position `@type` (e.g. `"#{@type}"` in a raise message)
          # became an opaque MacroNodeValue whose text is the source "@type".
          if node.is_a?(Frontend::InstanceVarNode) && (owner = context.owner_type) &&
             intern_name(node.name) == "@type"
            return MacroTypeValue.new(owner.name, owner, owner.is_struct?, owner.is_module?, owner.is_abstract?,
              owner.superclass_name, owner.type_parameters)
          end

          case Frontend.node_kind(node)
          when .number?
            literal = Frontend.node_literal_string(node) || "0"
            macro_number_value_from_literal(literal)
          when .string?
            if string_node = node.as?(Frontend::StringNode)
              evaluate_command_literal_to_macro_value(expr_id, string_node, context) ||
                MacroStringValue.new(Frontend.node_literal_string(node) || "")
            else
              MacroStringValue.new(Frontend.node_literal_string(node) || "")
            end
          when .symbol?
            MacroSymbolValue.from_literal(Frontend.node_literal_string(node) || "")
          when .char?
            MacroCharValue.new(Frontend.node_literal_string(node) || "")
          when .bool?
            literal = Frontend.node_literal_string(node)
            MacroBoolValue.new(literal == "true")
          when Frontend::NodeKind::Nil
            MacroNilLiteralValue.new
          when .identifier?, .constant?
            name = Frontend.node_literal_string(node)
            if name && (macro_val = macro_variable_value(name, context))
              macro_val
            elsif name && constant_like_name?(name)
              resolve_scoped_macro_value(name, context) || MacroIdValue.new(name)
            else
              MacroIdValue.new(name || "")
            end
          else
            if node.is_a?(Frontend::StringInterpolationNode)
              return evaluate_command_literal_to_macro_value(expr_id, node, context) ||
                MacroStringValue.new(evaluate_string_interpolation(node, context))
            elsif node.is_a?(Frontend::RegexNode)
              return MacroRegexValue.new(String.new(node.pattern), String.new(node.flags))
            elsif node.is_a?(Frontend::ArrayLiteralNode)
              values = node.elements.map { |elem| evaluate_to_macro_value(elem, context) }
              return MacroArrayValue.new(values)
            elsif node.is_a?(Frontend::TupleLiteralNode)
              values = node.elements.map { |elem| evaluate_to_macro_value(elem, context) }
              return MacroTupleValue.new(values)
            elsif node.is_a?(Frontend::HashLiteralNode)
              entries = node.entries.map do |entry|
                {
                  evaluate_to_macro_value(entry.key, context),
                  evaluate_to_macro_value(entry.value, context),
                }
              end
              return MacroHashValue.new(entries)
            elsif node.is_a?(Frontend::NamedTupleLiteralNode)
              entries = {} of String => MacroValue
              node.entries.each do |entry|
                key = intern_name(entry.key)
                if ENV["DEBUG_MACRO_TYPE"]?
                  STDERR.puts "[MACRO_NAMED_TUPLE_ENTRY] raw_key=#{String.new(entry.key).inspect} interned=#{key.inspect}"
                end
                entries[key] = evaluate_to_macro_value(entry.value, context)
              end
              return MacroNamedTupleValue.new(entries)
            elsif node.is_a?(Frontend::RangeNode)
              # Evaluated macro-body nodes are not necessarily owned by the
              # primary source buffer (interpolation expressions, for example,
              # use payload-local spans). Keep them structural; the provider is
              # reserved for unevaluated argument ASTs from expr_to_macro_value.
              return MacroRangeValue.new(expr_id, @arena, @string_pool)
            elsif node.is_a?(Frontend::BinaryNode)
              return evaluate_binary_to_macro_value(node, context)
            elsif node.is_a?(Frontend::UnaryNode)
              operator = String.new(node.operator)
              if operator == "!"
                # Original visit(Not): BoolLiteral of the negated truthiness. The
                # parser also lowers `{% unless c %}` to `!c`, so without this arm
                # the node fell through to an always-truthy MacroNodeValue.
                return MacroBoolValue.new(!evaluate_to_macro_value(node.operand, context).truthy?)
              elsif operator == "+" || operator == "-" || operator == "~"
                operand = evaluate_to_macro_value(node.operand, context)
                if operand.is_a?(MacroNumberValue)
                  if result = operand.unary_operation(operator)
                    return result
                  end
                end
              end
            elsif node.is_a?(Frontend::IsANode)
              # The parser gives `is_a?` its own AST node. Its value must be
              # the same BoolLiteral in assignments, output, and conditional
              # operands; an opaque source AST would always be truthy.
              receiver = evaluate_to_macro_value(node.expression, context)
              type_name = intern_name(node.target_type)
              result = receiver.call_method("is_a?", [MacroIdValue.new(type_name)], nil)
              if ENV["DEBUG_MACRO_COND"]?
                STDERR.puts "[MACRO_COND] is_a? recv=#{receiver.class_name} expected=#{type_name} -> #{result.truthy?}"
              end
              return result
            elsif node.is_a?(Frontend::TernaryNode)
              condition_value = evaluate_to_macro_value(node.condition, context)
              branch = condition_value.truthy? ? node.true_branch : node.false_branch
              return evaluate_to_macro_value(branch, context)
            elsif node.is_a?(Frontend::MemberAccessNode)
              return evaluate_member_access_to_macro_value(node, context)
            elsif node.is_a?(Frontend::IndexNode)
              return evaluate_index_to_macro_value(node, context)
            elsif node.is_a?(Frontend::CallNode)
              return evaluate_call_to_macro_value(node, context)
            elsif Frontend.node_kind(node).raise?
              # A synthesized RaiseNode is not executable in Crystal's macro
              # interpreter. Source-level `raise` calls are handled by the
              # dedicated call path below, as in Crystal's top-level macro
              # builtin.
              raise MacroEvaluationError.new("can't execute Raise in a macro")
            elsif node.is_a?(Frontend::YieldNode)
              text = macro_block_text(context)
              if ENV["DEBUG_MACRO_YIELD"]?
                block_idx = context.block_id.try(&.index) || -1
                STDERR.puts "[MACRO_YIELD] block_id=#{block_idx} len=#{text.bytesize}"
              end
              return text.empty? ? macro_nil_value : MacroIdValue.new(text)
            elsif node.is_a?(Frontend::IfNode)
              cond_result, cond_ctx = evaluate_condition(node.condition, context)
              if cond_result
                return evaluate_body_expressions(node.then_body, cond_ctx)
              end
              if elsifs = node.elsifs
                elsifs.each do |elsif_branch|
                  branch_result, branch_ctx = evaluate_condition(elsif_branch.condition, context)
                  if branch_result
                    return evaluate_body_expressions(elsif_branch.body, branch_ctx)
                  end
                end
              end
              if else_body = node.else_body
                return evaluate_body_expressions(else_body, context)
              end
              # Crystal's AST represents a missing `else` as Nop (via
              # Expressions.from(nil)); preserve that distinction from `nil`.
              return MacroNopValue.new
            elsif node.is_a?(Frontend::BeginNode)
              # Stock Crystal reduces a handler-free `begin ... end` to an
              # Expressions node. The macro interpreter visits each expression
              # in order and leaves the last value as the result; an empty
              # sequence keeps its initial Nop value. ExceptionHandler is not
              # executable by the stock macro interpreter, so reject rescue,
              # else, and ensure forms instead of silently evaluating/skipping
              # their body.
              ensure_macro_begin_supported!(node)

              result = MacroNopValue.new.as(MacroValue)
              node.body.each do |body_expr_id|
                result = evaluate_to_macro_value(body_expr_id, context)
              end
              return result
            elsif node.is_a?(Frontend::AssignNode)
              if value = assign_macro_target(node.target, context) { evaluate_to_macro_value(node.value, context) }
                return value
              end
              return evaluated_macro_node_value(expr_id)
            elsif node.is_a?(Frontend::MultipleAssignNode)
              return evaluate_macro_multiple_assignment(expr_id, node, context)
            elsif node.is_a?(Frontend::TypeDeclarationNode) || node.is_a?(Frontend::GenericNode)
              return evaluated_macro_node_value(expr_id)
            elsif node.is_a?(Frontend::PathNode)
              name = path_to_string(node, preserve_root: true)
              if scoped_macro_value = resolve_scoped_macro_value(name, context)
                return scoped_macro_value
              end
              return name.empty? ? macro_nil_value : MacroIdValue.new(name)
            end

            evaluated_macro_node_value(expr_id)
          end
        end

        private def macro_node_value(expr_id : ExprId) : MacroNodeValue
          provider = current_node_source_provider
          MacroNodeValue.new(expr_id, @arena, @string_pool, provider, provider.nil? ? nil : @arena)
        end

        private def macro_range_value(expr_id : ExprId) : MacroRangeValue
          provider = current_node_source_provider
          MacroRangeValue.new(expr_id, @arena, @string_pool, provider, provider.nil? ? nil : @arena)
        end

        private def ensure_macro_begin_supported!(node : Frontend::BeginNode) : Nil
          return if node.rescue_clauses.nil? && node.else_body.nil? && node.ensure_body.nil?

          raise MacroEvaluationError.new("can't execute ExceptionHandler in a macro")
        end

        private def macro_output_expression_uses_value_evaluator?(expr_id : ExprId) : Bool
          node = node_for_expr?(expr_id)
          return false unless node

          if grouping = node.as?(Frontend::GroupingNode)
            return macro_output_expression_uses_value_evaluator?(grouping.expression)
          end

          # A conditional expression and a sequence both return a MacroValue;
          # rendering either as statement text would discard its final value.
          node.is_a?(Frontend::BeginNode) || node.is_a?(Frontend::IfNode)
        end

        private def current_node_source_provider : Proc(ExprId, String?)?
          provider = @node_source_provider
          owner = @node_source_provider_arena
          return nil unless provider && owner && owner.same?(@arena)
          provider
        end

        # Values produced while interpreting macro-body AST are not guaranteed
        # to have spans in the expander's primary source buffer. In particular,
        # interpolation child expressions have payload-local spans. They remain
        # structural unless they came from a source-owned argument value.
        private def evaluated_macro_node_value(expr_id : ExprId) : MacroNodeValue
          MacroNodeValue.new(expr_id, @arena, @string_pool)
        end

        private def macro_node_source_slice(
          expr_id : ExprId,
          arena : Frontend::ArenaLike,
          source : String,
        ) : String?
          return nil if expr_id.invalid? || expr_id.index < 0 || expr_id.index >= arena.size
          span = arena[expr_id].span
          return nil if span.start_offset < 0 || span.end_offset <= span.start_offset
          return nil if span.end_offset > source.bytesize
          source.byte_slice(span.start_offset, span.end_offset - span.start_offset)
        end

        private def evaluate_string_interpolation(node : Frontend::StringInterpolationNode, context : Context) : String
          source_segments = nil
          if source = @macro_source
            span = node.span
            start = span.start_offset
            length = span.end_offset - span.start_offset
            if length > 2 && start >= 0 && start < source.bytesize
              length = source.bytesize - start if start + length > source.bytesize
              raw = source.byte_slice(start, length)
              if raw.starts_with?('"') && raw.ends_with?('"') && raw.size >= 2
                content = raw[1..-2]
                segments = [] of String
                i = 0
                while i < content.size
                  text_start = i
                  while i < content.size
                    break if i + 1 < content.size && content[i] == '#' && content[i + 1] == '{'
                    i += 1
                  end
                  segments << content[text_start...i]
                  break if i >= content.size
                  i += 2
                  brace_depth = 1
                while i < content.size && brace_depth > 0
                  if content[i] == '{'
                    brace_depth += 1
                  elsif content[i] == '}'
                    brace_depth -= 1
                  end
                  i += 1 if brace_depth > 0
                end
                i += 1 if brace_depth == 0 && i < content.size
              end
                text_piece_count = node.pieces.count { |piece| piece.kind.text? }
                source_segments = segments if segments.size >= text_piece_count
              end
            end
          end

          text_index_start = 0
          if source_segments && (first_piece = node.pieces.first?)
            text_index_start = first_piece.kind.expression? ? 1 : 0
          end
          value = String.build do |io|
            text_index = text_index_start
            node.pieces.each do |piece|
              case piece.kind
              when Frontend::StringPiece::Kind::Text
                text = source_segments ? source_segments[text_index]? : piece.text
                text_index += 1
                io << (text || "")
              when Frontend::StringPiece::Kind::Expression
                if expr_id = piece.expr
                  piece_value = evaluate_to_macro_value(expr_id, context)
                  if piece_value.is_a?(MacroStringValue)
                    io << piece_value.value
                  else
                    io << piece_value.to_id
                  end
                end
              end
            end
          end
          if ENV["DEBUG_MACRO_INTERP"]?
            pieces = node.pieces.map_with_index do |piece, idx|
              case piece.kind
              when Frontend::StringPiece::Kind::Text
                "text#{idx}=#{piece.text.inspect}"
              when Frontend::StringPiece::Kind::Expression
                expr_id = piece.expr
                expr = expr_id ? @arena[expr_id] : nil
                literal = expr ? Frontend.node_literal_string(expr) : nil
                detail = "expr#{idx}=#{expr.class} literal=#{literal.inspect}"
                if expr.is_a?(Frontend::MemberAccessNode)
                  detail += " member=#{intern_name(expr.member)}"
                  obj = @arena[expr.object]
                  detail += " obj=#{obj.class}"
                elsif expr.is_a?(Frontend::CallNode)
                  callee = @arena[expr.callee]
                  detail += " callee=#{callee.class} args=#{expr.args.size}"
                  expr.args.each_with_index do |arg_id, arg_idx|
                    arg_node = @arena[arg_id]
                    detail += " arg#{arg_idx}=#{arg_node.class}"
                    if arg_node.is_a?(Frontend::CallNode)
                      inner_callee = @arena[arg_node.callee]
                      detail += " inner_callee=#{inner_callee.class}"
                      if inner_callee.is_a?(Frontend::MemberAccessNode)
                        detail += " inner_member=#{intern_name(inner_callee.member)}"
                        inner_obj = @arena[inner_callee.object]
                        detail += " inner_obj=#{inner_obj.class}"
                      end
                    elsif arg_node.is_a?(Frontend::MemberAccessNode)
                      detail += " arg_member=#{intern_name(arg_node.member)}"
                    end
                  end
                end
                detail
              else
                "piece#{idx}=unknown"
              end
            end
            span = node.span
            source_slice = nil
            if source = @macro_source
              start = span.start_offset
              length = span.end_offset - span.start_offset
              if length > 0 && start >= 0 && start < source.bytesize
                length = source.bytesize - start if start + length > source.bytesize
                source_slice = source.byte_slice(start, length)
              end
            end
            segments_debug = source_segments ? source_segments.map(&.inspect).join(",") : "nil"
            STDERR.puts "[MACRO_INTERP] span=#{span.start_offset}-#{span.end_offset} src=#{source_slice.inspect} value=#{value.inspect} text_index_start=#{text_index_start} segments=[#{segments_debug}] pieces=#{pieces.join(" | ")}"
          end
          value
        end

        private def evaluate_member_access_to_macro_value(node : Frontend::MemberAccessNode, context : Context) : MacroValue
          if reflection_value = evaluate_type_reflection_collection_value(node, context)
            return reflection_value
          end

          obj = @arena[node.object]
          member = intern_name(node.member)

          # `@type` has no MacroValue form here (it would become an opaque
          # MacroNodeValue whose members are all nil), so `@type.name` inside a
          # longer chain such as `@type.name.stringify` must use the
          # owner-type-aware text evaluation.
          type_ivar_receiver = obj.is_a?(Frontend::InstanceVarNode) && intern_name(obj.name) == "@type"
          base_value = if type_ivar_receiver
                         nil
                       elsif type_value = macro_type_value_for_path_receiver(obj, context)
                         type_value
                       elsif obj.is_a?(Frontend::IdentifierNode)
                         name = Frontend.node_literal_string(obj)
                         name ? macro_variable_value(name, context) : nil
                       else
                         evaluate_to_macro_value(node.object, context)
                       end
          if ENV["DEBUG_MACRO_SPLAT"]? && member == "splat"
            STDERR.puts "[MACRO_SPLAT] obj=#{obj.class} base=#{base_value.class_name if base_value}"
          end

          if base_value
            result = call_macro_value_method(base_value, member, [] of MacroValue, nil, context)
            return result
          end

          fallback = evaluate_member_access_expression(node, context)
          fallback.empty? ? macro_nil_value : MacroIdValue.new(fallback)
        end

        # A constant path naming a type (`Foo.name`, `A::B.name`) is a TypeNode
        # receiver, not an identifier: without this the member access fell back
        # to text evaluation, which only knows macro variables, and expanded to "".
        # Macro variables of the same name keep precedence. Without a semantic
        # symbol table (HIR lowering), the type is resolved by the owner-supplied
        # `type_value_resolver` in the lowering context.
        private def macro_type_value_for_path_receiver(obj, context : Context) : MacroValue?
          name = case obj
                 when Frontend::IdentifierNode, Frontend::ConstantNode
                   Frontend.node_literal_string(obj)
                 when Frontend::PathNode
                   path_to_string(obj)
                 else
                   nil
                 end
          return nil if name.nil? || !constant_like_name?(name)
          return nil if context.variables.has_key?(name)
          return nil if substitute_macro_path_head(name, context)

          case symbol = resolve_named_type_symbol(obj, context)
          when ClassSymbol
            type_params = symbol.type_parameters
            full_name = if type_params && !type_params.empty?
                          "#{symbol.name}(#{type_params.join(", ")})"
                        else
                          symbol.name
                        end
            MacroTypeValue.new(full_name, symbol, symbol.is_struct?, symbol.is_module?, symbol.is_abstract?,
              symbol.superclass_name, type_params)
          when ModuleSymbol
            MacroTypeValue.new(symbol.name, nil, false, true, false, nil, symbol.type_parameters)
          when EnumSymbol
            MacroTypeValue.new(symbol.name, nil, true, false, false, nil, nil)
          else
            @type_value_resolver.try(&.call(name))
          end
        end

        private def evaluate_binary_to_macro_value(node : Frontend::BinaryNode, context : Context) : MacroValue
          op = String.new(node.operator)
          left = evaluate_to_macro_value(node.left, context)
          # Original interpreter visit(And)/visit(Or): short-circuit and yield
          # the deciding operand (not a Bool), right side evaluated lazily.
          case op
          when "&&"
            return left.truthy? ? evaluate_to_macro_value(node.right, context) : left
          when "||"
            return left.truthy? ? left : evaluate_to_macro_value(node.right, context)
          end
          right = evaluate_to_macro_value(node.right, context)

          # TypeNode#< / <= / > / >= (subtype relation). The hierarchy lives in
          # the owner, so it is supplied by `type_relation_resolver`.
          if left.is_a?(MacroTypeValue) && right.is_a?(MacroTypeValue) &&
             (relation = @type_relation_resolver)
            case op
            when "<"  then return MacroBoolValue.new(left.name != right.name && relation.call(left.name, right.name))
            when "<=" then return MacroBoolValue.new(relation.call(left.name, right.name))
            when ">"  then return MacroBoolValue.new(left.name != right.name && relation.call(right.name, left.name))
            when ">=" then return MacroBoolValue.new(relation.call(right.name, left.name))
            end
          end

          if ENV["DEBUG_MACRO_ASSIGN"]? && (op == "**" || op == "//")
            STDERR.puts "[MACRO_BIN] op=#{op} left=#{left.class_name} right=#{right.class_name}"
          end

          case op
          when "+"
            if left.is_a?(MacroArrayValue) && right.is_a?(MacroArrayValue)
              return MacroArrayValue.new(left.elements + right.elements)
            end
            if left.is_a?(MacroStringValue) && right.is_a?(MacroStringValue)
              return MacroStringValue.new(left.value + right.value)
            end
          end

          # Delegate numeric operations to MacroNumberValue when possible.
          left.call_method(op, [right], nil)
        end

        # A parenthesized block shorthand (`select(&.foo)`) is represented by
        # the parser as a BlockNode in CallNode.args rather than CallNode.block.
        # Keep that syntax-level block out of regular macro arguments and route
        # it through the same evaluator as an explicit trailing block.
        private def extract_macro_call_block_argument(
          args : Array(ExprId),
          explicit_block_id : ExprId?
        ) : Tuple(Array(ExprId), ExprId?)
          return {args, explicit_block_id} if explicit_block_id
          return {args, nil} if args.empty?

          last_id = args.last
          return {args[0...-1], last_id} if @arena[last_id].is_a?(Frontend::BlockNode)

          {args, nil}
        end

        # Evaluate call expression and return MacroValue
        # Supports annotation() calls returning MacroAnnotationValue
        private def evaluate_call_to_macro_value(node : Frontend::CallNode, context : Context) : MacroValue
          callee_id = node.callee
          return macro_nil_value unless callee_id
          callee = @arena[callee_id]
          if callee.is_a?(Frontend::IdentifierNode)
            direct_name = source_backed_literal_string(callee_id, callee)
            if ENV["DEBUG_MACRO_IF_PHASE"]?
              STDERR.puts "[MACRO_IF_PHASE] call_direct_name size=#{direct_name ? direct_name.bytesize : -1} text=#{direct_name || ""}"
            end
            if ascii_bytes_eq?(direct_name, "flag?") || ascii_bytes_eq?(direct_name, "flag")
              return MacroBoolValue.new(evaluate_flag_call_bool(node, context))
            elsif ascii_bytes_eq?(direct_name, "compare_versions")
              return evaluate_compare_versions_call(node, context)
            elsif ascii_bytes_eq?(direct_name, "raise")
              # Crystal treats top-level `raise` as a compile-time macro
              # builtin. Propagate it immediately so a later Begin expression
              # cannot mask the first error.
              message = node.args.map { |arg| evaluate_to_macro_value(arg, context).to_id }.join(" ")
              raise MacroEvaluationError.new(message)
            end
          end
          if ENV["DEBUG_MACRO_CALL"]?
            literal = Frontend.node_literal_string(callee) if callee.is_a?(Frontend::IdentifierNode)
            STDERR.puts "[MACRO_CALL] callee=#{callee.class} literal=#{literal.inspect if literal}"
            if callee.is_a?(Frontend::MemberAccessNode)
              STDERR.puts "[MACRO_CALL] member=#{intern_name(callee.member)}"
            end
          end

          if implicit = unwrap_implicit_receiver_call(node, context)
            receiver, member, args, named_arg_values, block = implicit
            if block
              return evaluate_blocked_macro_call(receiver, member, args, named_arg_values, block, context)
            end
            result = call_macro_value_method(receiver, member, args, named_arg_values, context)
            return result unless result.is_a?(MacroNilValue)
          end

          if callee.is_a?(Frontend::MemberAccessNode)
            obj = callee.object
            obj_node = @arena[obj]
            member = intern_name(callee.member)

            if member == "has_constant?"
              if symbol = resolve_named_type_symbol(obj_node, context)
                return evaluate_has_constant_call(symbol, node, context)
              end
            end

            # Handle annotation/annotations returning MacroAnnotationValue
            if member == "annotation" || member == "annotations"
              return evaluate_annotation_to_macro_value(callee.object, obj_node, node, member, context)
            end

            # General MacroValue method calls (properties.map, kwargs.empty?, etc.)
            receiver = macro_type_value_for_path_receiver(obj_node, context) || evaluate_to_macro_value(obj, context)
            if !receiver.is_a?(MacroNilValue)
              arg_ids, block_id = extract_macro_call_block_argument(node.args, node.block)
              args = arg_ids.map { |arg| evaluate_to_macro_value(arg, context) }
              named_arg_values = node.named_args.try do |named|
                values = {} of String => MacroValue
                named.each do |named_arg|
                  values[intern_name(named_arg.name)] = evaluate_to_macro_value(named_arg.value, context)
                end
                values
              end

              if blk_id = block_id
                blk_node = @arena[blk_id].as(Frontend::BlockNode)
                return evaluate_blocked_macro_call(receiver, member, args, named_arg_values, blk_node, context)
              end

              result = call_macro_value_method(receiver, member, args, named_arg_values, context)
              return result unless result.is_a?(MacroNilValue)
            end
          end

          # Fallback: evaluate as string and wrap
          str_val = evaluate_call_expression(node, context)
          if str_val.empty?
            macro_nil_value
          else
            MacroIdValue.new(str_val)
          end
        end

        private def evaluate_compare_versions_call(node : Frontend::CallNode, context : Context) : MacroValue
          if node.args.size != 2
            emit_error("compare_versions expects exactly 2 arguments", node.callee)
            return macro_nil_value
          end

          first = macro_id(evaluate_to_macro_value(node.args[0], context).to_id)
          second = macro_id(evaluate_to_macro_value(node.args[1], context).to_id)

          if cmp = compare_macro_version_strings(first, second)
            MacroNumberValue.new(cmp)
          else
            emit_error("compare_versions expects valid semantic versions", node.callee)
            macro_nil_value
          end
        end

        private record MacroSemver, major : Int64, minor : Int64, patch : Int64, prerelease : String?

        private def compare_macro_version_strings(left : String, right : String) : Int64?
          left_version = parse_macro_semver(left)
          right_version = parse_macro_semver(right)
          return nil unless left_version && right_version

          return -1_i64 if left_version.major < right_version.major
          return 1_i64 if left_version.major > right_version.major
          return -1_i64 if left_version.minor < right_version.minor
          return 1_i64 if left_version.minor > right_version.minor
          return -1_i64 if left_version.patch < right_version.patch
          return 1_i64 if left_version.patch > right_version.patch

          compare_macro_prerelease(left_version.prerelease, right_version.prerelease)
        end

        private def parse_macro_semver(text : String) : MacroSemver?
          index = 0
          major_part = read_macro_version_number(text, index)
          return nil unless major_part
          major, index = major_part
          return nil unless index < text.bytesize && text.byte_at(index) == '.'.ord.to_u8
          index += 1

          minor_part = read_macro_version_number(text, index)
          return nil unless minor_part
          minor, index = minor_part
          return nil unless index < text.bytesize && text.byte_at(index) == '.'.ord.to_u8
          index += 1

          patch_part = read_macro_version_number(text, index)
          return nil unless patch_part
          patch, index = patch_part

          prerelease = nil
          if index < text.bytesize && text.byte_at(index) == '-'.ord.to_u8
            prerelease_start = index + 1
            index = prerelease_start
            while index < text.bytesize && text.byte_at(index) != '+'.ord.to_u8
              return nil unless macro_semver_identifier_byte?(text.byte_at(index)) || text.byte_at(index) == '.'.ord.to_u8
              index += 1
            end
            return nil if index == prerelease_start
            prerelease = text.byte_slice(prerelease_start, index - prerelease_start)
          end

          if index < text.bytesize && text.byte_at(index) == '+'.ord.to_u8
            index += 1
            return nil if index >= text.bytesize
            while index < text.bytesize
              return nil unless macro_semver_identifier_byte?(text.byte_at(index)) || text.byte_at(index) == '.'.ord.to_u8
              index += 1
            end
          end

          return nil unless index == text.bytesize
          MacroSemver.new(major, minor, patch, prerelease)
        end

        private def read_macro_version_number(text : String, start_index : Int32) : Tuple(Int64, Int32)?
          index = start_index
          return nil if index >= text.bytesize
          return nil unless ascii_digit_byte?(text.byte_at(index))

          value = 0_i64
          while index < text.bytesize && ascii_digit_byte?(text.byte_at(index))
            value = value * 10 + (text.byte_at(index).to_i64 - '0'.ord.to_i64)
            index += 1
          end
          {value, index}
        end

        private def compare_macro_prerelease(left : String?, right : String?) : Int64
          if left
            return -1_i64 unless right
          else
            return right ? 1_i64 : 0_i64
          end

          left_text = left.not_nil!
          right_text = right.not_nil!
          left_index = 0
          right_index = 0

          loop do
            left_end = macro_prerelease_identifier_end(left_text, left_index)
            right_end = macro_prerelease_identifier_end(right_text, right_index)
            cmp = compare_macro_prerelease_identifier(left_text, left_index, left_end, right_text, right_index, right_end)
            return cmp unless cmp == 0

            left_done = left_end >= left_text.bytesize
            right_done = right_end >= right_text.bytesize
            return 0_i64 if left_done && right_done
            return -1_i64 if left_done
            return 1_i64 if right_done
            left_index = left_end + 1
            right_index = right_end + 1
          end
        end

        private def macro_prerelease_identifier_end(text : String, start_index : Int32) : Int32
          index = start_index
          while index < text.bytesize && text.byte_at(index) != '.'.ord.to_u8
            index += 1
          end
          index
        end

        private def compare_macro_prerelease_identifier(left : String, left_start : Int32, left_end : Int32, right : String, right_start : Int32, right_end : Int32) : Int64
          left_numeric = macro_prerelease_identifier_numeric?(left, left_start, left_end)
          right_numeric = macro_prerelease_identifier_numeric?(right, right_start, right_end)
          if left_numeric && right_numeric
            left_value = macro_prerelease_identifier_number(left, left_start, left_end)
            right_value = macro_prerelease_identifier_number(right, right_start, right_end)
            return -1_i64 if left_value < right_value
            return 1_i64 if left_value > right_value
            return 0_i64
          end
          return -1_i64 if left_numeric && !right_numeric
          return 1_i64 if !left_numeric && right_numeric
          compare_macro_prerelease_identifier_lex(left, left_start, left_end, right, right_start, right_end)
        end

        private def macro_prerelease_identifier_numeric?(text : String, start_index : Int32, end_index : Int32) : Bool
          return false if start_index >= end_index
          index = start_index
          while index < end_index
            return false unless ascii_digit_byte?(text.byte_at(index))
            index += 1
          end
          true
        end

        private def macro_prerelease_identifier_number(text : String, start_index : Int32, end_index : Int32) : Int64
          value = 0_i64
          index = start_index
          while index < end_index
            value = value * 10 + (text.byte_at(index).to_i64 - '0'.ord.to_i64)
            index += 1
          end
          value
        end

        private def compare_macro_prerelease_identifier_lex(left : String, left_start : Int32, left_end : Int32, right : String, right_start : Int32, right_end : Int32) : Int64
          left_index = left_start
          right_index = right_start
          while left_index < left_end && right_index < right_end
            left_byte = left.byte_at(left_index)
            right_byte = right.byte_at(right_index)
            return -1_i64 if left_byte < right_byte
            return 1_i64 if left_byte > right_byte
            left_index += 1
            right_index += 1
          end
          return -1_i64 if left_index >= left_end && right_index < right_end
          return 1_i64 if right_index >= right_end && left_index < left_end
          0_i64
        end

        private def ascii_digit_byte?(byte : UInt8) : Bool
          byte >= '0'.ord.to_u8 && byte <= '9'.ord.to_u8
        end

        private def macro_semver_identifier_byte?(byte : UInt8) : Bool
          ascii_digit_byte?(byte) ||
            (byte >= 'a'.ord.to_u8 && byte <= 'z'.ord.to_u8) ||
            (byte >= 'A'.ord.to_u8 && byte <= 'Z'.ord.to_u8) ||
            byte == '-'.ord.to_u8
        end

        private def evaluate_has_constant_call(symbol : Symbol, node : Frontend::CallNode, context : Context) : MacroValue
          return MacroBoolValue.new(false) unless arg = node.args[0]?

          constant_name = evaluate_to_macro_value(arg, context).to_id
          MacroBoolValue.new(symbol_has_constant?(symbol, constant_name))
        end

        private def symbol_has_constant?(symbol : Symbol, name : String) : Bool
          clean_name = name.lstrip(':')
          case symbol
          when ClassSymbol
            scope_has_constant?(symbol.scope, clean_name) || platform_lib_constant?(symbol.name, clean_name)
          when ModuleSymbol
            scope_has_constant?(symbol.scope, clean_name) || platform_lib_constant?(symbol.name, clean_name)
          when EnumSymbol
            symbol.members.has_key?(clean_name) || scope_has_constant?(symbol.scope, clean_name)
          else
            false
          end
        end

        private def platform_lib_constant?(owner_name : String, constant_name : String) : Bool
          return false unless owner_name == "LibC"

          is_darwin = @flags.includes?("darwin")
          is_linux = @flags.includes?("linux")
          is_bsd = @flags.includes?("freebsd") || @flags.includes?("openbsd") || @flags.includes?("netbsd") || @flags.includes?("dragonfly")

          case constant_name
          when "EVFILT_USER", "NOTE_TRIGGER", "EV_UDATA_SPECIFIC",
               "EVFILT_READ", "EVFILT_WRITE", "EVFILT_TIMER", "EV_ADD", "EV_DELETE", "EV_CLEAR", "EV_EOF", "EV_ERROR",
               "NOTE_NSECONDS"
            is_darwin || is_bsd
          when "EPOLL_CTL_ADD", "EPOLL_CTL_DEL", "EPOLL_CTL_MOD", "EPOLLIN", "EPOLLOUT", "EPOLLERR", "EPOLLHUP"
            is_linux
          when "IOURING_SETUP_SQPOLL", "IORING_ENTER_GETEVENTS"
            is_linux
          when "CLOCK_MONOTONIC", "TIOCGWINSZ", "TIOCSCTTY", "O_CLOEXEC", "O_DIRECTORY", "O_NONBLOCK", "SOCK_CLOEXEC"
            is_darwin || is_linux || is_bsd
          when "SIGRTMIN"
            is_linux || is_bsd
          else
            false
          end
        end

        private def scope_has_constant?(scope : SymbolTable, name : String) : Bool
          symbol = scope.lookup_local(name)
          case symbol
          when ConstantSymbol, ClassSymbol, ModuleSymbol, EnumSymbol, AliasSymbol
            true
          else
            false
          end
        end

        private def unwrap_implicit_receiver_call(
          node : Frontend::CallNode,
          context : Context
        ) : {MacroValue, String, Array(MacroValue), Hash(String, MacroValue)?, Frontend::BlockNode?}?
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] unwrap enter args=#{node.args.size}"
          end
          callee = @arena[node.callee]
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] unwrap after_callee kind=#{Frontend.node_kind(callee).value}"
          end
          return nil unless callee.is_a?(Frontend::IdentifierNode)
          return nil unless node.args.size == 1

          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] unwrap before_arg0"
          end
          inner_node = @arena[node.args.unsafe_fetch(0)]
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] unwrap after_arg0 kind=#{Frontend.node_kind(inner_node).value}"
          end
          return nil unless inner_node.is_a?(Frontend::CallNode)

          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] unwrap before_inner_callee"
          end
          inner_callee = @arena[inner_node.callee]
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] unwrap after_inner_callee kind=#{Frontend.node_kind(inner_callee).value}"
          end
          return nil unless inner_callee.is_a?(Frontend::MemberAccessNode)

          inner_obj = @arena[inner_callee.object]
          return nil unless inner_obj.is_a?(Frontend::ImplicitObjNode)

          receiver = evaluate_to_macro_value(node.callee, context)
          member = intern_name(inner_callee.member)
          arg_ids, block_id = extract_macro_call_block_argument(inner_node.args, inner_node.block)
          args = arg_ids.map { |arg| evaluate_to_macro_value(arg, context) }
          named_arg_values = inner_node.named_args.try do |named|
            values = {} of String => MacroValue
            named.each do |named_arg|
              values[intern_name(named_arg.name)] = evaluate_to_macro_value(named_arg.value, context)
            end
            values
          end
          block_node = block_id.try { |blk| @arena[blk].as(Frontend::BlockNode) }

          {receiver, member, args, named_arg_values, block_node}
        end

        private def evaluate_blocked_macro_call(
          receiver : MacroValue,
          member : String,
          args : Array(MacroValue),
          named_args : Hash(String, MacroValue)?,
          block : Frontend::BlockNode,
          context : Context
        ) : MacroValue
          if member == "to_i" && (receiver.class_name == "StringLiteral" || receiver.class_name == "MacroId")
            raise ArgumentError.new("StringLiteral#to_i is not expected to be invoked with a block")
          end

          if member == "splat" && (receiver.is_a?(MacroArrayValue) || receiver.is_a?(MacroTupleValue))
            raise ArgumentError.new("#{receiver.class_name}#splat is not expected to be invoked with a block")
          end

          if receiver.is_a?(MacroRangeValue)
            if member.in?("begin", "end", "excludes_end?", "to_a")
              raise MacroEvaluationError.new("RangeLiteral##{member} does not accept a block")
            end
            if member.in?("map", "each")
              check_macro_range_arguments(member, args, named_args)
            end
            unless member.in?("map", "each")
              raise MacroEvaluationError.new("RangeLiteral##{member} is not implemented with a block")
            end
            if member.in?("map", "each")
              elements = expand_macro_range(receiver, context)
              return macro_nil_value unless elements
              receiver = MacroArrayValue.new(elements)
            end
          end

          # Only a receiver/method pair handled below may consume a block.
          # A block cannot be erased by falling through to the blockless API.
          supported = case receiver
                      when MacroArrayValue
                        member.in?("map", "select", "reject", "each", "each_with_index", "all?", "any?")
                      when MacroNamedTupleValue
                        member.in?("map", "select", "reject", "each")
                      else
                        false
                      end
          unless supported
            raise MacroEvaluationError.new("#{receiver.class_name}##{member} is not implemented with a block")
          end

          unless args.empty? && (named_args.nil? || named_args.not_nil!.empty?)
            raise MacroEvaluationError.new("#{receiver.class_name}##{member} expects no arguments")
          end

          case member
          when "map", "select", "reject"
            evaluate_macro_block_map(receiver, member, block, context)
          when "all?", "any?"
            evaluate_macro_block_quantifier(receiver.as(MacroArrayValue), member, block, context)
          else
            evaluate_macro_block_each(receiver, member, block, context)
          end
        end

        # `array.each { |x| ... }` / `each_with_index { |x, i| ... }`.
        # Mirrors original Crystal `ArrayLiteral#each` (macros/methods.cr): the
        # block body runs with STATEMENT semantics (via `evaluate_expression`)
        # so mutating statements inside the body — notably `arr[i] = value` —
        # take effect. Returns nil like the original.
        private def evaluate_macro_block_each(
          receiver : MacroValue,
          member : String,
          block : Frontend::BlockNode,
          context : Context
        ) : MacroValue
          case receiver
          when MacroArrayValue
            receiver.elements.each_with_index do |elem, idx|
              values = [elem] of MacroValue
              if member == "each_with_index"
                values << MacroNumberValue.new(idx.to_i64)
              end
              evaluate_block_body_statements(block, context, values)
            end
          when MacroNamedTupleValue
            receiver.entries.each do |key, value|
              values = [MacroIdValue.new(key).as(MacroValue), value]
              evaluate_block_body_statements(block, context, values)
            end
          end
          macro_nil_value
        end

        # Evaluate a block body with statement semantics: each body expression
        # goes through `evaluate_expression`, so assignments (`x = ...`) and
        # index assignments (`arr[i] = ...`) are applied. Block params are bound
        # in the shared variable map. Yielded bindings and scalar assignments
        # made in the body remain visible afterward, matching Crystal's macro
        # interpreter.
        private def evaluate_block_body_statements(
          block : Frontend::BlockNode,
          context : Context,
          values : Array(MacroValue)
        ) : Nil
          bind_block_context(block, context, values)
          block.body.each do |expr_id|
            evaluate_expression(expr_id, context)
          end
        end

        # Crystal's macro interpreter writes yielded block arguments into the
        # same macro-variable map and leaves those bindings visible afterward.
        # Missing arguments do not overwrite outer variables. If no outer value
        # exists, the missing identifier is diagnosed only if evaluated.
        private def bind_block_context(
          block : Frontend::BlockNode,
          context : Context,
          values : Array(MacroValue)
        ) : Nil
          return unless params = block.params

          params.each_with_index do |param, idx|
            next unless param_name = param.name
            name = intern_name(param_name)
            if value = values[idx]?
              context.variables[name] = value
            end
          end
        end

        private def evaluate_macro_block_map(
          receiver : MacroValue,
          member : String,
          block : Frontend::BlockNode,
          context : Context
        ) : MacroValue
          case receiver
          when MacroArrayValue
            results = [] of MacroValue
            receiver.elements.each do |elem|
              values = [elem] of MacroValue
              predicate = evaluate_block_body(block, context, values)
              case member
              when "map"
                results << predicate
              when "select"
                results << elem if predicate.truthy?
              when "reject"
                results << elem unless predicate.truthy?
              end
            end
            if ENV["DEBUG_MACRO_MAP"]? && member == "map"
              mapped = results.map(&.to_id)
              STDERR.puts "[MACRO_MAP] size=#{mapped.size} values=#{mapped.inspect}"
            end
            return MacroArrayValue.new(results)
          when MacroNamedTupleValue
            results = [] of MacroValue
            filtered = {} of String => MacroValue
            receiver.entries.each do |key, value|
              values = [MacroIdValue.new(key).as(MacroValue), value]
              predicate = evaluate_block_body(block, context, values)
              case member
              when "map"
                results << predicate
              when "select"
                filtered[key] = value if predicate.truthy?
              when "reject"
                filtered[key] = value unless predicate.truthy?
              end
            end
            return MacroArrayValue.new(results) if member == "map"
            MacroNamedTupleValue.new(filtered)
          else
            return macro_nil_value
          end
        end

        # ArrayLiteral#all? and #any? evaluate the block once per visited
        # element and stop at the first result that decides the answer. The
        # block evaluator binds its first formal in the shared macro-variable
        # map, matching Crystal's interpreter behavior; later formals are left
        # untouched because these methods yield only one value.
        private def evaluate_macro_block_quantifier(
          receiver : MacroArrayValue,
          member : String,
          block : Frontend::BlockNode,
          context : Context
        ) : MacroValue
          all = member == "all?"

          receiver.elements.each do |elem|
            predicate = evaluate_block_body(block, context, [elem] of MacroValue)
            if all
              return MacroBoolValue.new(false) unless predicate.truthy?
            else
              return MacroBoolValue.new(true) if predicate.truthy?
            end
          end

          MacroBoolValue.new(all)
        end

        private def evaluate_block_body(
          block : Frontend::BlockNode,
          context : Context,
          values : Array(MacroValue)
        ) : MacroValue
          bind_block_context(block, context, values)
          if ENV["DEBUG_MACRO_BLOCK"]?
            names = block.params.try(&.map do |param|
              name = param.name
              case name
              when Slice(UInt8)
                intern_name(name)
              when String
                name
              else
                ""
              end
            end) || [] of String
            value_desc = values.map(&.to_macro_output)
            STDERR.puts "[MACRO_BLOCK] params=#{names.join(",")} values=#{value_desc.inspect}"
            block.body.each_with_index do |expr_id, idx|
              expr = @arena[expr_id]
              literal = Frontend.node_literal_string(expr)
              STDERR.puts "[MACRO_BLOCK] body#{idx}=#{expr.class} literal=#{literal.inspect}"
              if expr.is_a?(Frontend::CallNode)
                callee = @arena[expr.callee]
                callee_lit = Frontend.node_literal_string(callee)
                STDERR.puts "[MACRO_BLOCK]   call callee=#{callee.class} literal=#{callee_lit.inspect} args=#{expr.args.size}"
              elsif expr.is_a?(Frontend::MemberAccessNode)
                obj = @arena[expr.object]
                STDERR.puts "[MACRO_BLOCK]   member=#{intern_name(expr.member)} obj=#{obj.class}"
              end
            end
          end

          result = macro_nil_value
          block.body.each do |expr_id|
            result = evaluate_to_macro_value(expr_id, context)
          end
          result
        end

        private def evaluate_body_expressions(exprs : Array(ExprId), context : Context) : MacroValue
          # Empty If/elsif branches are Nop nodes in Crystal's macro AST.
          # Keep an empty branch distinct from an explicit `nil` expression.
          result = MacroNopValue.new.as(MacroValue)
          exprs.each do |expr_id|
            result = evaluate_to_macro_value(expr_id, context)
          end
          result
        end

        private def macro_block_text(context : Context) : String
          return "" unless block_id = context.block_id
          provider = @source_provider
          return "" unless provider

          provider.call(block_id) || ""
        end

        private def macro_piece_text(piece : MacroPiece) : String?
          # Parser text has already applied macro escapes and trim markers.
          # A source span records provenance; it must not undo that decoding.
          if text = piece.text
            return text
          end
          if source = @macro_source
            if span = piece.span
              start = span.start_offset
              length = span.end_offset - span.start_offset
              if length > 0 && start >= 0 && start < source.bytesize
                if start + length > source.bytesize
                  length = source.bytesize - start
                end
                return source.byte_slice(start, length)
              end
            end
          end
          piece.text
        end

        # Evaluate annotation() call and return MacroAnnotationValue or MacroArrayValue
        private def evaluate_annotation_to_macro_value(
          obj_id : ExprId,
          obj,
          node : Frontend::CallNode,
          member : String,
          context : Context
        ) : MacroValue
          # @type.annotation(Foo)
          if obj.is_a?(Frontend::InstanceVarNode)
            ivar_name = intern_name(obj.name)
            if ivar_name == "@type" && context.owner_type
              class_symbol = context.owner_type.as(ClassSymbol)

              filter_name = nil
              if arg0_id = node.args[0]?
                filter_name = annotation_type_full_name(arg0_id)
              end

              matching = if filter_name
                           class_symbol.annotations.select { |info| info.full_name == filter_name }
                         else
                           class_symbol.annotations
                         end

              if member == "annotation"
                return matching.first?.try { |ann| MacroAnnotationValue.new(ann) } || macro_nil_value
              else # annotations
                return MacroArrayValue.new(matching.map { |ann| MacroAnnotationValue.new(ann).as(MacroValue) })
              end
            end
            return macro_nil_value
          end

          # ivar.annotation(Foo) where ivar is a macro variable
          if obj.is_a?(Frontend::IdentifierNode) && context.owner_type
            id_name = Frontend.node_literal_string(obj) || ""
            macro_val = macro_variable_value(id_name, context)

            # If it's a MacroMetaVarValue, use its annotation method
            if macro_val.is_a?(MacroMetaVarValue)
              filter_name = nil
              if arg0_id = node.args[0]?
                filter_name = annotation_type_full_name(arg0_id)
              end
              filter_arg = filter_name ? MacroIdValue.new(filter_name) : nil
              args = filter_arg ? [filter_arg.as(MacroValue)] : [] of MacroValue
              return macro_val.call_method(member, args, nil)
            end

            # Legacy: base_name is ivar name string
            base_name = macro_val ? macro_val.to_macro_output : ""
            if !base_name.empty?
              class_symbol = context.owner_type.as(ClassSymbol)

              filter_name = nil
              if arg0_id = node.args[0]?
                filter_name = annotation_type_full_name(arg0_id)
              end

              infos = class_symbol.ivar_annotations[base_name]? || [] of AnnotationInfo
              matching = if filter_name
                           infos.select { |info| info.full_name == filter_name }
                         else
                           infos
                         end

              if member == "annotation"
                return matching.first?.try { |ann| MacroAnnotationValue.new(ann) } || macro_nil_value
              else # annotations
                return MacroArrayValue.new(matching.map { |ann| MacroAnnotationValue.new(ann).as(MacroValue) })
              end
            end
          end

          # The receiver can be an expression such as
          # `@type.instance_vars.first`, not only a direct `@type` or a macro
          # variable identifier. Evaluate that expression so its MacroMetaVarValue
          # keeps the actual declaring owner (and AnnotationInfo keeps its source
          # arena) through annotation lookup.
          receiver = evaluate_to_macro_value(obj_id, context)
          if receiver.is_a?(MacroMetaVarValue) || receiver.is_a?(MacroTypeValue)
            filter_name = nil
            if arg0_id = node.args[0]?
              filter_name = annotation_type_full_name(arg0_id)
            end
            args = if filter_name
                     [MacroIdValue.new(filter_name).as(MacroValue)]
                   else
                     [] of MacroValue
                   end
            return receiver.call_method(member, args, nil)
          end

          macro_nil_value
        end

        private def maybe_record_macro_body_output(body_id : ExprId, body_node : Frontend::MacroLiteralNode, pieces_count : Int32, output : String) : Nil
          stats_on = @macro_body_output_stats
          dump_on = MacroBodyOutputStatsDump.enabled?
          return unless stats_on || dump_on || @macro_body_giant_diag

          span = body_node.span
          path = @macro_source_path || "(unknown)"
          sz = output.bytesize.to_i64

          MacroBodyOutputStatsDump.record(path, body_id, span, pieces_count, sz) if dump_on

          key = String.build do |io|
            io << "L" << span.start_line << '-' << span.end_line
            io << " pieces=" << pieces_count
            io << " body_id=" << body_id
          end

          cum = sz
          calls = 1

          if stats_on
            prev = @macro_body_cumulative_bytes[key]? || 0_i64
            cum = prev + sz
            @macro_body_cumulative_bytes[key] = cum
            calls = (@macro_body_call_count[key]? || 0) + 1
            @macro_body_call_count[key] = calls

            if sz >= @macro_body_stat_single_threshold || cum >= @macro_body_stat_cumulative_threshold
              src_sz = @macro_source.try(&.bytesize) || 0
              STDERR.puts "[MACRO_BODY_OUTPUT_STAT] macro_file=#{path.inspect} call_count=#{calls} single_bytes=#{sz} cumulative_bytes=#{cum} macro_source_bytesize=#{src_sz} #{key}"
            end
          end

          if @macro_body_giant_diag && (sz >= @macro_body_giant_single_bytes || cum >= @macro_body_giant_cumulative_bytes)
            STDERR.puts(String.build do |io|
              io << '{'
              MacroDiagJson.write_string_field(io, "kind", "macro_body_giant", first: true)
              MacroDiagJson.write_string_field(io, "macro_file", path)
              MacroDiagJson.write_int_field(io, "span_start_line", span.start_line)
              MacroDiagJson.write_int_field(io, "span_end_line", span.end_line)
              MacroDiagJson.write_int_field(io, "pieces_count", pieces_count)
              MacroDiagJson.write_int_field(io, "single_bytes", sz)
              MacroDiagJson.write_int_field(io, "cumulative_bytes", cum)
              MacroDiagJson.write_int_field(io, "call_count", calls)
              io << '}'
            end)
          end
        end

        # Execute a compile-time macro statement without emitting its value.
        # This is deliberately limited to statement structure already represented
        # by the AST; ordinary expression emission keeps its existing path.
        private def evaluate_macro_statement(expr_id : ExprId, context : Context) : Nil
          node = node_for_expr?(expr_id)
          return unless node

          if node.is_a?(Frontend::MacroExpressionNode)
            evaluate_macro_statement(node.expression, context)
          elsif node.is_a?(Frontend::GroupingNode)
            evaluate_macro_statement(node.expression, context)
          elsif node.is_a?(Frontend::BeginNode)
            ensure_macro_begin_supported!(node)

            node.body.each do |statement_id|
              evaluate_macro_statement(statement_id, context)
            end
          elsif node.is_a?(Frontend::IfNode)
            selected, branch_context = evaluate_condition(node.condition, context)
            if selected
              node.then_body.each do |statement_id|
                evaluate_macro_statement(statement_id, branch_context)
              end
              return
            end

            if elsif_branches = node.elsifs
              elsif_branches.each do |elsif_branch|
                selected, branch_context = evaluate_condition(elsif_branch.condition, branch_context)
                if selected
                  elsif_branch.body.each do |statement_id|
                    evaluate_macro_statement(statement_id, branch_context)
                  end
                  return
                end
              end
            end

            if else_body = node.else_body
              else_body.each do |statement_id|
                evaluate_macro_statement(statement_id, branch_context)
              end
            end
          elsif node.is_a?(Frontend::UnlessNode)
            condition, branch_context = evaluate_condition(node.condition, context)
            branch = condition ? node.else_branch : node.then_branch
            if branch
              branch.each do |statement_id|
                evaluate_macro_statement(statement_id, branch_context)
              end
            end
          else
            evaluate_expression(expr_id, context)
          end
          nil
        end

        # Keep output-enabled interpolation and statement-position macro
        # pieces consistent in the top-level and nested control-range walkers.
        # Nil means that the piece executed for effects and emits no text.
        private def evaluate_macro_expression_piece(expr_id : ExprId, context : Context) : String?
          if expression_node = node_for_expr?(expr_id)
            if expression_node.is_a?(Frontend::MacroExpressionNode) && !expression_node.output
              evaluate_macro_statement(expression_node.expression, context)
              return nil
            end
          end

          evaluate_expression(expr_id, context)
        end

        private def evaluate_macro_body(body_id : ExprId, context : Context) : String
          debug_macro_body = !!ENV["DEBUG_MACRO_BODY_PHASE"]?
          STDERR.puts "[MACRO_BODY_PHASE] phase=enter body=#{body_id.index}" if debug_macro_body
          # Get MacroLiteral node (works with typed or legacy nodes)
          body_node = @arena[body_id]
          STDERR.puts "[MACRO_BODY_PHASE] phase=after_fetch kind=#{Frontend.node_kind(body_node).value}" if debug_macro_body
          return "" unless body_node.is_a?(Frontend::MacroLiteralNode)
          pieces = body_node.pieces
          pieces_count = pieces.size.to_i32
          source = @macro_source
          prev_span_end : Int32? = nil
          STDERR.puts "[MACRO_BODY_PHASE] phase=before_build pieces=#{pieces_count} source=#{source ? 1 : 0}" if debug_macro_body

          # Phase 87B-3: Use indexed loop to handle control flow jumps
          result = String.build do |str|
            index = 0

            while index < pieces.size
              STDERR.puts "[MACRO_BODY_PHASE] phase=loop_entry idx=#{index}" if debug_macro_body
              piece = pieces.unsafe_fetch(index)
              STDERR.puts "[MACRO_BODY_PHASE] phase=after_piece idx=#{index} kind=#{piece.kind.value}" if debug_macro_body
              span = source ? piece.span : nil
              STDERR.puts "[MACRO_BODY_PHASE] phase=after_span idx=#{index} span=#{span ? 1 : 0}" if debug_macro_body
              if source && span && prev_span_end
                gap = span.start_offset - prev_span_end
                if gap > 0 && prev_span_end < source.bytesize
                  length = gap
                  if prev_span_end + length > source.bytesize
                    length = source.bytesize - prev_span_end
                  end
                  gap_slice = source.byte_slice(prev_span_end, length)
                  str << gap_slice if ascii_whitespace_gap?(gap_slice)
                end
              end

              case piece.kind
              when .text?
                STDERR.puts "[MACRO_BODY_PHASE] phase=text idx=#{index}" if debug_macro_body
                # Plain text - append as-is
                if text = macro_piece_text(piece)
                  str << text
                end
                index += 1
              when .expression?
                STDERR.puts "[MACRO_BODY_PHASE] phase=expression idx=#{index}" if debug_macro_body
                if expr_id = piece.expr
                  if value = evaluate_macro_expression_piece(expr_id, context)
                    if value.empty? && context.preserve_unresolved_expressions?
                      if raw = macro_piece_source(piece)
                        value = raw
                      end
                    end
                    str << value
                  end
                end
                index += 1
              when .statement?
                # Inline `{% if c; expr; end %}` body: effects only, no output.
                if expr_id = piece.expr
                  evaluate_to_macro_value(expr_id, context)
                end
                index += 1
              when .macro_var?
                STDERR.puts "[MACRO_BODY_PHASE] phase=macro_var idx=#{index}" if debug_macro_body
                if name = piece.macro_var_name
                  value = context.macro_var(name)
                  unless value
                    fresh = fresh_macro_var_name(name)
                    context.set_macro_var(name, fresh)
                    value = fresh
                  end
                  str << value
                end
                index += 1
              when .control_start?
                STDERR.puts "[MACRO_BODY_PHASE] phase=control idx=#{index} keyword=#{piece.control_keyword || ""}" if debug_macro_body
                # {% if %}, {% for %}, {% begin %} - delegate to specialized handlers
                keyword = piece.control_keyword

                if keyword == "if" || keyword == "unless"
                  STDERR.puts "[MACRO_BODY_PHASE] phase=before_if idx=#{index}" if debug_macro_body
                  output_part, new_index = evaluate_if_block(pieces, index, context)
                  STDERR.puts "[MACRO_BODY_PHASE] phase=after_if idx=#{index} new=#{new_index} bytes=#{output_part.bytesize}" if debug_macro_body
                  str << output_part
                  index = new_index
                elsif keyword == "for"
                  STDERR.puts "[MACRO_BODY_PHASE] phase=before_for idx=#{index}" if debug_macro_body
                  output_part, new_index = evaluate_for_block(pieces, index, context)
                  STDERR.puts "[MACRO_BODY_PHASE] phase=after_for idx=#{index} new=#{new_index} bytes=#{output_part.bytesize}" if debug_macro_body
                  str << output_part
                  index = new_index
                elsif keyword == "begin"
                  STDERR.puts "[MACRO_BODY_PHASE] phase=before_begin idx=#{index}" if debug_macro_body
                  output_part, new_index = evaluate_begin_block(pieces, index, context)
                  STDERR.puts "[MACRO_BODY_PHASE] phase=after_begin idx=#{index} new=#{new_index} bytes=#{output_part.bytesize}" if debug_macro_body
                  str << output_part
                  index = new_index
                else
                  # Unknown control keyword
                  emit_warning("Unknown control keyword: #{keyword}", body_id)
                  index += 1
                end
              else
                STDERR.puts "[MACRO_BODY_PHASE] phase=other idx=#{index}" if debug_macro_body
                # Skip standalone control flow markers (elsif, else, end)
                # These are handled inside evaluate_if_block
                index += 1
              end
              STDERR.puts "[MACRO_BODY_PHASE] phase=loop_done idx=#{index}" if debug_macro_body
              prev_span_end = span.end_offset if source && span
            end
          end

          STDERR.puts "[MACRO_BODY_PHASE] phase=after_build bytes=#{result.bytesize}" if debug_macro_body
          maybe_record_macro_body_output(body_id, body_node, pieces_count, result)
          STDERR.puts "[MACRO_BODY_PHASE] phase=leave" if debug_macro_body
          result
        end

        private def ascii_whitespace_gap?(text : String) : Bool
          idx = 0
          size = text.bytesize
          while idx < size
            return false if text.byte_at(idx) > 32
            idx += 1
          end
          true
        end

        private def macro_piece_source(piece : MacroPiece) : String?
          source = @macro_source
          span = piece.span
          return nil unless source && span

          start = span.start_offset
          finish = span.end_offset
          return nil if start < 0 || finish <= start || start >= source.bytesize

          length = finish - start
          length = source.bytesize - start if start + length > source.bytesize
          source.byte_slice(start, length)
        end

        private def resolve_macro_source(macro_symbol : MacroSymbol) : String?
          body_node = @arena[macro_symbol.body]
          if source = source_for_span(body_node.span)
            return source
          end

          node = @arena[macro_symbol.node_id]
          source_for_span(node.span)
        end

        private def source_for_span(span : Frontend::Span) : String?
          if source = @macro_source
            return source if span.end_offset <= source.bytesize
          end

          sources = case @arena
                    when Frontend::AstArena
                      @arena.extra_sources
                    when Frontend::VirtualArena
                      @arena.extra_sources
                    when Frontend::PageArena
                      @arena.extra_sources
                    else
                      [] of String
                    end

          return nil if sources.empty?
          sources.find { |source| span.end_offset <= source.bytesize } || sources.first?
        end

        private def source_for_node(node_id : ExprId, span : Frontend::Span) : String?
          if generated_source = @generated_sources[node_id.index]?
            return generated_source
          end
          if provider = @macro_source_provider
            if source = provider.call(node_id)
              return source if span.end_offset <= source.bytesize
            end
          end

          source_for_span(span)
        end

        private def source_text_for_node(node_id : ExprId, span : Frontend::Span) : String?
          source = source_for_node(node_id, span)
          return nil unless source

          start = span.start_offset
          finish = span.end_offset
          return nil if start < 0 || finish <= start || start >= source.bytesize

          length = finish - start
          length = source.bytesize - start if start + length > source.bytesize
          source.byte_slice(start, length)
        end

        private def source_backed_literal_string(node_id : ExprId, node) : String?
          if text = source_text_for_node(node_id, node.span)
            return text unless text.empty?
          end

          Frontend.node_literal_string(node)
        end

        private def ascii_bytes_eq?(text : String?, literal : String) : Bool
          return false unless text
          return false unless text.bytesize == literal.bytesize

          index = 0
          while index < literal.bytesize
            return false unless text.byte_at(index) == literal.byte_at(index)
            index += 1
          end

          true
        end

        private def command_literal?(node_id : ExprId, span : Frontend::Span) : Bool
          text = source_text_for_node(node_id, span)
          return false unless text
          text.starts_with?('`') && text.ends_with?('`')
        end

        private def evaluate_command_literal_to_macro_value(
          node_id : ExprId,
          node : Frontend::StringNode | Frontend::StringInterpolationNode,
          context : Context
        ) : MacroValue?
          return nil unless command_literal?(node_id, node.span)

          command = if node.is_a?(Frontend::StringNode)
                      Frontend.node_literal_string(node) || ""
                    else
                      evaluate_string_interpolation(node.as(Frontend::StringInterpolationNode), context)
                    end

          output = execute_macro_command(command, node_id)
          MacroIdValue.new(output)
        end

        private def execute_macro_command(command : String, location : ExprId) : String
          output = IO::Memory.new
          error = IO::Memory.new

          status = begin
            Process.run("sh", ["-c", command], output: output, error: error)
          rescue ex
            message = "error executing command: #{command}: #{ex.message}"
            emit_error(message, location)
            raise MacroCommandError.new(message)
          end

          unless status.success?
            err = error.to_s.strip
            detail = err.empty? ? "exit #{status.exit_code}" : err
            message = "error executing command: #{command}: #{detail}"
            emit_error(message, location)
            raise MacroCommandError.new(message)
          end

          output.to_s
        end

        private def reparse(output : String, location : ExprId) : ExprId
          # A whitespace-only macro expansion is a valid "no AST" result.
          # Do not send an empty token stream through generated parser recovery.
          return ExprId.new(-1) if ascii_whitespace_gap?(output)

          @source_sink.try(&.call(output))
          # Create lexer from generated string
          lexer = Frontend::Lexer.new(output)

          # Create parser with existing arena (uses Phase 87B-2 constructor)
          parser = Frontend::Parser.new(lexer, @arena, recovery_mode: @recovery_mode)

          begin
            first_generated_index = @arena.size
            program = parser.parse_program

            # Check for parse errors
            if parser.diagnostics.any?
              # Emit diagnostic: macro generated invalid syntax
              parse_errors = parser.diagnostics.map(&.message).join("; ")
              emit_error("Macro expansion generated invalid syntax: #{parse_errors}. Generated code: \"#{output}\"", location)
              return ExprId.new(-1)
            end

            roots = program.roots
            expanded_id = if roots.empty?
                            ExprId.new(-1)
                          elsif roots.size == 1
                            roots.first
                          else
                            first_span = @arena[roots.first].span
                            last_span = @arena[roots.last].span
                            begin_node = Frontend::BeginNode.new(first_span.cover(last_span), roots)
                            @arena.add_typed(begin_node)
                          end
            unless expanded_id.invalid?
              generated_index = first_generated_index
              while generated_index < @arena.size
                @generated_sources[generated_index] = output
                generated_index += 1
              end
            end
            expanded_id
          rescue ex
            # Catch any parser exceptions
            emit_error("Failed to parse macro expansion: #{ex.message}. Generated code: \"#{output}\"", location)
            ExprId.new(-1)
          end
        end

        private def assign_macro_target(target_id : ExprId, context : Context, & : -> MacroValue) : MacroValue?
          target = node_for_expr?(target_id)
          case target
          when Frontend::IdentifierNode
            name = Frontend.node_literal_string(target)
            return unless name
            assigned = yield
            context.variables[name] = assigned unless name == "_"
            if ENV["DEBUG_MACRO_ASSIGN"]?
              STDERR.puts "[MACRO_ASSIGN] #{name}=#{assigned.class_name}: #{assigned.to_macro_output[0, 80].inspect}"
            end
            assigned
          when Frontend::IndexNode
            apply_macro_index_assignment(target, context) { yield }
          end
        end

        private def evaluate_macro_multiple_assignment(
          expr_id : ExprId,
          node : Frontend::MultipleAssignNode,
          context : Context
        ) : MacroValue
          rhs = evaluate_to_macro_value(node.value, context)
          targets = node.targets
          splat_index = targets.index { |id| node_for_expr?(id).is_a?(Frontend::SplatNode) }

          middle_splat = splat_index && 0 < splat_index < targets.size - 1
          if middle_splat || context.flag?("strict_multi_assign")
            size = rhs.call_method("size", [] of MacroValue, nil)
            unless size.is_a?(MacroNumberValue)
              raise ArgumentError.new("undefined macro method '#{rhs.class_name}#size'")
            end
            mismatch = splat_index ? size.to_i < targets.size - 1 : size.to_i != targets.size
            raise ArgumentError.new("Multiple assignment count mismatch") if mismatch
          end

          last = macro_nil_value
          targets.each_with_index do |target_id, index|
            if splat = node_for_expr?(target_id).as?(Frontend::SplatNode)
              target_id = splat.expr
              # Crystal skips the range lookup entirely for a discarded rest.
              target = node_for_expr?(target_id)
              next if target.is_a?(Frontend::IdentifierNode) && Frontend.node_literal_string(target) == "_"
            end

            assigned = assign_macro_target(target_id, context) do
              if index == splat_index
                range = index..(index - targets.size)
                case rhs
                when MacroArrayValue
                  elements = rhs.elements[range]?
                  elements ? MacroArrayValue.new(elements) : MacroNilLiteralValue.new
                when MacroTupleValue
                  elements = rhs.elements[range]?
                  elements ? MacroTupleValue.new(elements) : MacroNilLiteralValue.new
                else
                  raise ArgumentError.new("cannot destructure a rest from #{rhs.class_name}")
                end
              else
                slot = splat_index && index > splat_index ? index - targets.size : index
                case rhs
                when MacroArrayValue, MacroTupleValue
                  rhs.elements[slot]? || MacroNilLiteralValue.new
                when MacroAnnotationValue, MacroHashValue
                  value = rhs.call_method("[]", [MacroNumberValue.new(slot.to_i64).as(MacroValue)], nil)
                  value.is_a?(MacroNilValue) ? MacroNilLiteralValue.new : value
                else
                  raise ArgumentError.new("cannot destructure #{rhs.class_name} with a numeric index")
                end
              end
            end
            unless assigned
              raise ArgumentError.new("can only assign to variables or writable indexes")
            end
            last = assigned
          end
          last
        rescue ex : ArgumentError
          message = ex.message || "Invalid macro multiple assignment"
          emit_error(message, expr_id)
          raise MacroEvaluationError.new(message)
        end

        private def evaluate_expression(expr_id : ExprId, context : Context) : String
          node = node_for_expr?(expr_id)
          return "" unless node

          # Output expressions render their value; statement directives execute
          # their AST for effects and never contribute generated source text.
          if node.is_a?(Frontend::MacroExpressionNode)
            unless node.output
              evaluate_macro_statement(node.expression, context)
              return ""
            end
            if macro_output_expression_uses_value_evaluator?(node.expression)
              return evaluate_to_macro_value(node.expression, context).to_macro_output
            end
            rendered = evaluate_expression(node.expression, context)
            # A yielded AST is one source expression even when its body contains
            # several statements. Match Crystal's output MacroExpression boundary;
            # do not change yield values used by macro statement evaluation.
            if node_for_expr?(node.expression).is_a?(Frontend::YieldNode) && !rendered.empty?
              return "begin\n#{rendered}\nend"
            end
            return rendered
          end

          if node.is_a?(Frontend::GroupingNode)
            return evaluate_expression(node.expression, context)
          end

          # A multi-statement `{% ... %}` directive parses to a sequence of
          # statements wrapped in a BeginNode. Evaluate each with statement
          # semantics (so assignments and side-effecting calls apply) and emit
          # nothing — a `{% %}` directive itself produces no output text.
          if node.is_a?(Frontend::BeginNode)
            ensure_macro_begin_supported!(node)

            node.body.each do |stmt_id|
              evaluate_expression(stmt_id, context)
            end
            return ""
          end

          # Keep ordinary assignment emission unchanged while sharing its
          # effects with value-position evaluation.
          if node.is_a?(Frontend::AssignNode)
            assign_macro_target(node.target, context) { evaluate_to_macro_value(node.value, context) }
            return ""
          end

          # Complex nodes that benefit from MacroValue evaluation
          if node.is_a?(Frontend::StringInterpolationNode) ||
             node.is_a?(Frontend::BinaryNode) ||
             node.is_a?(Frontend::UnaryNode) ||
              node.is_a?(Frontend::TernaryNode) ||
              node.is_a?(Frontend::IsANode) ||
             node.is_a?(Frontend::CallNode) ||
             node.is_a?(Frontend::MultipleAssignNode) ||
             node.is_a?(Frontend::YieldNode)
            return evaluate_to_macro_value(expr_id, context).to_macro_output
          end

          case Frontend.node_kind(node)
          when .number?
            # Number literal: 42, 3.14
            Frontend.node_literal_string(node) || ""
          when .string?
            # Use the value evaluator for literal classification as well as
            # quoting, so command literals execute in output expressions too.
            evaluate_to_macro_value(expr_id, context).to_macro_output
          when .char?
            # Char literal: 'a'
            literal = Frontend.node_literal_string(node) || ""
            literal.empty? ? "" : "'#{literal}'"
          when .symbol?
            # Symbol literal: :foo
            literal = Frontend.node_literal_string(node) || ""
            return "" if literal.empty?
            literal.starts_with?(":") ? literal : ":#{literal}"
          when .macro_var?
            literal = Frontend.node_literal_string(node)
            return "" unless literal
            if value = context.macro_var(literal)
              value
            else
              fresh = fresh_macro_var_name(literal)
              context.set_macro_var(literal, fresh)
              fresh
            end
          when .identifier?, .constant?
            # Variable reference: look up in context
            if name = Frontend.node_literal_string(node)
              if ENV["DEBUG_MACRO_TYPE"]? && name == "type"
                if macro_val = context.variables[name]?
                  STDERR.puts "[MACRO_VAR] type class=#{macro_val.class_name} value=#{macro_val.to_macro_output.inspect}"
                else
                  STDERR.puts "[MACRO_VAR] type missing from context, available=#{context.variables.keys.join(", ")}"
                end
              end
              if ENV["DEBUG_MACRO_VAR"]? && name == "property"
                if macro_val = context.variables[name]?
                  STDERR.puts "[MACRO_VAR] property type=#{macro_val.class_name} value=#{macro_val.to_macro_output.inspect}"
                else
                  STDERR.puts "[MACRO_VAR] property missing"
                end
              end
              if ENV["DEBUG_MACRO_ASSIGN"]? && name == "bytesize"
                if macro_val = context.variables[name]?
                  STDERR.puts "[MACRO_VAR] bytesize=#{macro_val.to_macro_output}"
                else
                  STDERR.puts "[MACRO_VAR] bytesize missing"
                end
              end
              if macro_val = macro_variable_value(name, context)
                macro_val.to_macro_output
              elsif constant_like_name?(name)
                resolve_scoped_macro_value(name, context).try(&.to_macro_output) || ""
              else
                ""
              end
            else
              ""
            end
          when .bool?
            # Boolean: true/false
            Frontend.node_literal_string(node) || ""
          when Frontend::NodeKind::Nil
            # Literal output and parameter/default output share source identity.
            evaluate_to_macro_value(expr_id, context).to_macro_output
          else
            # Additional support for type-reflection and simple member chains
            if node.is_a?(Frontend::InstanceVarNode)
              evaluate_instance_var_expression(node, context)
            elsif node.is_a?(Frontend::MemberAccessNode)
              # Output uses the same AST-valued dispatch as assignments and chains.
              # The legacy text fallback silently discarded literal receivers.
              evaluate_member_access_to_macro_value(node, context).to_macro_output
            elsif node.is_a?(Frontend::PathNode)
              name = path_to_string(node)
              resolve_scoped_macro_value(name, context).try(&.to_macro_output) || name
            elsif node.is_a?(Frontend::RangeNode)
              evaluate_to_macro_value(expr_id, context).to_macro_output
            elsif node.is_a?(Frontend::IndexNode)
              # Handle ann[:key] index access
              evaluate_index_expression(node, context)
            elsif node.is_a?(Frontend::TypeofNode)
              # typeof(expr) - return type name as string for macro output
              evaluate_typeof_expression(node, context)
            elsif node.is_a?(Frontend::SizeofNode)
              # sizeof(Type) - return size placeholder for macro output
              evaluate_sizeof_expression(node, context)
            elsif node.is_a?(Frontend::AlignofNode)
              # alignof(Type) - return alignment placeholder
              evaluate_alignof_expression(node, context)
            elsif node.is_a?(Frontend::InstanceAlignofNode)
              # instance_alignof(Type) - return instance alignment placeholder
              evaluate_instance_alignof_expression(node, context)
            else
              # Unsupported expression type for Phase 87B-2
              # Return empty string (graceful degradation)
              ""
            end
          end
        end

        # Output and nested evaluation must use the same receiver/index AST.
        # A chain such as block.args[0] is not a bare variable receiver.
        private def evaluate_index_expression(node : Frontend::IndexNode, context : Context) : String
          evaluate_index_to_macro_value(node, context).to_macro_output
        end

        private def evaluate_index_to_macro_value(node : Frontend::IndexNode, context : Context) : MacroValue
          obj = @arena[node.object]

          base_value : MacroValue? = nil
          if obj.is_a?(Frontend::IdentifierNode)
            name = Frontend.node_literal_string(obj)
            if name
              base_value = macro_variable_value(name, context)
            end
          end

          base_value ||= evaluate_to_macro_value(node.object, context)
          return macro_nil_value if base_value.is_a?(MacroNilValue)

          index_expr_id = node.indexes.first?
          return macro_nil_value unless index_expr_id

          index_value = evaluate_to_macro_value(index_expr_id, context)
          if index_value.is_a?(MacroRangeValue) && node.indexes.size != 1
            raise MacroEvaluationError.new("macro range indexing expects one index")
          end
          call_macro_value_method(base_value, "[]", [index_value], nil, context)
        end

        private def call_macro_value_method(
          receiver : MacroValue,
          member : String,
          args : Array(MacroValue),
          named_args : Hash(String, MacroValue)?,
          context : Context,
        ) : MacroValue
          if receiver.is_a?(MacroArrayValue) && member.in?("all?", "any?")
            raise MacroEvaluationError.new("#{receiver.class_name}##{member} is expected to be invoked with a block, but no block was given")
          end

          if receiver.is_a?(MacroRangeValue)
            if member.in?("begin", "end", "excludes_end?", "to_a")
              check_macro_range_arguments(member, args, named_args)
            end
            case member
            when "map", "each"
              raise MacroEvaluationError.new("RangeLiteral##{member} expects a block")
            when "begin", "end"
              range = receiver.range
              endpoint = member == "begin" ? range.begin_expr : range.end_expr
              return with_macro_range_arena(receiver) { expr_to_macro_value(endpoint) }
            when "excludes_end?"
              return MacroBoolValue.new(receiver.range.exclusive)
            when "to_a"
              if elements = expand_macro_range(receiver, context)
                return MacroArrayValue.new(elements)
              end
              return macro_nil_value
            end
          elsif member == "[]" && (range = args.first?).is_a?(MacroRangeValue)
            if args.size != 1 || named_args.try(&.empty?) == false
              raise MacroEvaluationError.new("macro range indexing expects one index")
            end
            case receiver
            when MacroCharValue
              raise MacroEvaluationError.new("undefined macro method 'CharLiteral#[]'")
            when MacroStringValue, MacroIdValue, MacroSymbolValue
              text = receiver.value[macro_index_range(range, context)]
              case receiver
              when MacroIdValue
                return MacroIdValue.new(text)
              when MacroSymbolValue
                return MacroSymbolValue.new(text)
              else
                return MacroStringValue.new(text)
              end
            when MacroArrayValue, MacroTupleValue
              slice = macro_index_range(range, context)
              elements = receiver.elements[slice]?
              return MacroNilLiteralValue.new unless elements
              return receiver.is_a?(MacroArrayValue) ? MacroArrayValue.new(elements) : MacroTupleValue.new(elements)
            end
          end
          receiver.call_method(member, args, named_args)
        end

        private def check_macro_range_arguments(member : String, args : Array(MacroValue), named_args : Hash(String, MacroValue)?) : Nil
          unless args.empty? && named_args.try(&.empty?) != false
            raise MacroEvaluationError.new("RangeLiteral##{member} expects no arguments")
          end
        end

        private def with_macro_range_arena(range : MacroRangeValue, &)
          old_arena = @arena
          old_node_source_provider = @node_source_provider
          old_node_source_provider_arena = @node_source_provider_arena
          begin
            @arena = range.arena
            @node_source_provider = range.node_source_provider
            @node_source_provider_arena = range.node_source_provider_arena
            yield
          ensure
            @arena = old_arena
            @node_source_provider = old_node_source_provider
            @node_source_provider_arena = old_node_source_provider_arena
          end
        end

        private def macro_range_bounds(range : MacroRangeValue, context : Context) : Tuple(MacroValue, MacroValue)
          with_macro_range_arena(range) do
            node = range.range
            {evaluate_to_macro_value(node.begin_expr, context), evaluate_to_macro_value(node.end_expr, context)}
          end
        end

        private def macro_index_range(range : MacroRangeValue, context : Context) : Range(Int64?, Int64?)
          start, finish = macro_range_bounds(range, context)
          Range.new(macro_index_range_bound(start, "begin"), macro_index_range_bound(finish, "end"), range.range.exclusive)
        end

        private def macro_index_range_bound(value : MacroValue, endpoint : String) : Int64?
          case value
          when MacroNumberValue
            value.to_i
          when MacroNilLiteralValue
            nil
          else
            raise MacroEvaluationError.new("range #{endpoint} must be a NumberLiteral or NilLiteral, not #{value.class_name}")
          end
        end

        private def apply_macro_index_assignment(
          target : Frontend::IndexNode,
          context : Context,
          & : -> MacroValue
        ) : MacroValue?
          container = evaluate_to_macro_value(target.object, context)
          unless target.indexes.size == 1
            raise MacroEvaluationError.new("macro index assignment expects one index")
          end

          key = evaluate_to_macro_value(target.indexes[0], context)
          value = yield

          case container
          when MacroArrayValue, MacroTupleValue
            unless key.is_a?(MacroNumberValue)
              raise MacroEvaluationError.new("expected index argument to ArrayLiteral#[]= to be a number, not #{key.class_name}")
            end
            elements = container.elements
            index = key.to_i
            index += elements.size if index < 0
            unless 0 <= index < elements.size
              raise MacroEvaluationError.new("index out of bounds (index: #{index}, size: #{elements.size})")
            end
            elements[index] = value
          when MacroHashValue
            container.assign(key, value)
          when MacroNamedTupleValue
            unless key.is_a?(MacroIdValue) || key.is_a?(MacroSymbolValue) || (key.is_a?(MacroStringValue) && !key.is_a?(MacroCharValue))
              raise MacroEvaluationError.new("invalid NamedTupleLiteral#[]= key #{key.class_name}")
            end
            container.entries[key.to_id] = value
          else
            return nil
          end
          value
        end

        # Evaluate instance variable expressions used in macros
        # Currently only supports @type for type-reflection macros.
        private def evaluate_instance_var_expression(node, context : Context) : String
          name_slice = node.name
          name = intern_name(name_slice)
          if name == "@type"
            if owner = context.owner_type
              return owner.name
            end
          end
          ""
        end

        # Evaluate simple member access chains used in macros, such as
        #   @type.name
        #   @type.name.id.stringify
        #   ivar.id
        #   ivar.type
        #   ivar.has_default_value?
        private def evaluate_member_access_expression(node, context : Context) : String
          obj = @arena[node.object]
          member = intern_name(node.member)

          # The text fallback discards nil-like receivers. Predicates must use
          # the actual macro value, including an absent TypeDeclaration default.
          if member == "nil?"
            receiver = evaluate_to_macro_value(node.object, context)
            return receiver.call_method(member, [] of MacroValue, nil).to_macro_output
          end

          # Macro methods return AST values. Reflect the evaluated receiver,
          # including StringLiteral/MacroId results of calls such as gsub.
          if member == "class_name"
            receiver = evaluate_to_macro_value(node.object, context)
            return receiver.call_method(member, [] of MacroValue, nil).to_macro_output
          end

          # Handle @type.* type introspection methods directly
          if obj.is_a?(Frontend::InstanceVarNode)
            ivar_name = intern_name(obj.name)
            if ivar_name == "@type" && context.owner_type
              class_symbol = context.owner_type.not_nil!
              case member
              when "class?"
                return class_symbol.is_struct? || class_symbol.is_module? ? "false" : "true"
              when "struct?"
                return class_symbol.is_struct? ? "true" : ""
              when "module?"
                return class_symbol.is_module? ? "true" : "false"
              when "abstract?"
                return class_symbol.is_abstract? ? "true" : ""
              when "name"
                # @type.name returns full name with generic parameters by default
                base_name = class_symbol.name
                type_params = class_symbol.type_parameters
                if type_params && !type_params.empty?
                  return "#{base_name}(#{type_params.join(", ")})"
                else
                  return base_name
                end
              when "superclass"
                return class_symbol.superclass_name || ""
              end
            end
          end

          # Resolve base value (string or MacroValue)
          base_value, base_macro_value = case obj
                                         when Frontend::InstanceVarNode
                                           {evaluate_instance_var_expression(obj, context), nil}
                                         when Frontend::IdentifierNode
                                           var_name = Frontend.node_literal_string(obj) || ""
                                           if mv = macro_variable_value(var_name, context)
                                             {mv.to_macro_output, mv}
                                           else
                                             {"", nil}
                                           end
                                         when Frontend::StringInterpolationNode
                                           mv = evaluate_to_macro_value(node.object, context)
                                           {mv.to_macro_output, mv.is_a?(MacroNilValue) ? nil : mv}
                                         when Frontend::StringNode, Frontend::RangeNode
                                           mv = evaluate_to_macro_value(node.object, context)
                                           {mv.to_macro_output, mv}
                                         when Frontend::CallNode
                                           mv = evaluate_call_to_macro_value(obj, context)
                                           {mv.to_macro_output, mv}
                                         when Frontend::IndexNode
                                           mv = evaluate_index_to_macro_value(obj, context)
                                           {mv.to_macro_output, mv.is_a?(MacroNilValue) ? nil : mv}
                                         when Frontend::MemberAccessNode
                                           mv = evaluate_member_access_to_macro_value(obj, context)
                                           {mv.to_macro_output, mv.is_a?(MacroNilValue) ? nil : mv}
                                         else
                                           {"", nil}
                                         end
          # V2 safety: recursive evaluate_* calls may return corrupted String pointers
          if base_value.unsafe_as(Pointer(Void)).address < 4096_u64
            base_value = ""
          end

          if base_macro_value
            result = call_macro_value_method(base_macro_value, member, [] of MacroValue, nil, context)
            unless result.is_a?(MacroNilValue)
              return result.to_macro_output
            end
            # `name.value` should be empty when a TypeDeclaration has no default value.
            # Falling back to `base_value` here turns nil into truthy text and corrupts
            # getter/property macro expansion defaults.
            if member == "value" || member == "default_value"
              return ""
            end
          end

          # For @type.name and chained calls, just return the type name
          if base_value != "" && context.owner_type && member == "name"
            return base_value
          end

          # Phase 87B-6: .stringify - convert to string literal (add quotes)
          if member == "stringify"
            return macro_stringify(base_value)
          end

          # Phase 87B-6: .id - convert to identifier (remove quotes/symbol prefix)
          if member == "id"
            return macro_id(base_value)
          end

          # For .name, just return base value (ivar name or type name)
          if member == "name"
            return base_value
          end

          # Handle ivar metadata access via MacroMetaVarValue
          if base_macro_value.is_a?(MacroMetaVarValue)
            meta_var = base_macro_value.as(MacroMetaVarValue)
            result = meta_var.call_method(member, [] of MacroValue, nil)
            return result.to_macro_output
          end

          # Legacy: Handle ivar metadata access when base_value is an instance var name
          if context.owner_type && obj.is_a?(Frontend::IdentifierNode)
            var_name = Frontend.node_literal_string(obj) || ""
            if mv = macro_variable_value(var_name, context)
              ivar_name = mv.to_macro_output
              if !ivar_name.empty?
                class_symbol = context.owner_type.not_nil!
                if ivar_info = class_symbol.get_instance_var_info(ivar_name)
                  case member
                  when "type"
                    return ivar_info.type_annotation || ""
                  when "has_default_value?"
                    return ivar_info.has_default? ? "true" : ""
                  when "default_value"
                    if default_id = ivar_info.default_value
                      return stringify_expr(default_id)
                    end
                    return ""
                  end
                end
              end
            end
          end

          base_value
        end

        # Phase 87B-6: .stringify - wrap value in quotes to make it a string literal
        # "foo".stringify → "\"foo\""
        # foo.stringify → "\"foo\""
        # 42.stringify → "\"42\""
        private def macro_stringify(value : String) : String
          # If already a string literal (starts and ends with quotes), keep as is
          if value.starts_with?('"') && value.ends_with?('"')
            return value
          end
          # Otherwise wrap in quotes
          value.inspect
        end

        # Phase 87B-6: .id - remove quotes/symbol prefix to make identifier
        # "foo".id → foo
        # :foo.id → foo
        # foo.id → foo (no change)
        private def macro_id(value : String) : String
          # V2 safety: heap-allocated String pointers can be corrupted
          if value.unsafe_as(Pointer(Void)).address < 4096_u64
            return ""
          end
          # Remove string quotes
          if value.starts_with?('"') && value.ends_with?('"') && value.size >= 2
            return value[1..-2]
          end
          # Remove symbol prefix
          if value.starts_with?(':')
            return value[1..]
          end
          # Already an identifier
          value
        end

        # Count tuple type arguments in a name like "Tuple(Int32, String)".
        private def macro_tuple_size_from_type_name(type_name : String) : Int32?
          return nil unless type_name.starts_with?("Tuple(") && type_name.ends_with?(")")
          inner = type_name[6...-1]
          return 0 if inner.empty?
          depth = 0
          size = 1
          inner.each_char do |c|
            case c
            when '(' then depth += 1
            when ')' then depth -= 1
            when ',' then size += 1 if depth == 0
            end
          end
          size
        end

        # Phase 87B-6: .class_name - return AST node type name
        private def macro_class_name(node, context : Context) : String
          # For macro variables, resolve first
          if node.is_a?(Frontend::IdentifierNode)
            var_name = Frontend.node_literal_string(node) || ""
            if context.variables.has_key?(var_name)
              # This is a macro parameter - we don't track original node type
              # Return generic "MacroId" for now (matches Crystal behavior for resolved params)
              return "\"MacroId\""
            end
          end

          # Return node type name based on AST kind
          type_name = case Frontend.node_kind(node)
                      when .number?     then "NumberLiteral"
                      when .string?     then "StringLiteral"
                      when .symbol?     then "SymbolLiteral"
                      when .char?       then "CharLiteral"
                      when .bool?       then "BoolLiteral"
                      when Frontend::NodeKind::Nil then "NilLiteral"
                      when .identifier? then "MacroId"
                      else                   "ASTNode"
                      end
          "\"#{type_name}\""
        end

        # Evaluate simple call expressions, primarily to support
        #   @type.name.stringify
        #   @type.name(generic_args: false)
        #   @type.size
        #   @type.annotation(Foo)
        #   ivar.id.stringify
        private def evaluate_call_expression(node, context : Context) : String
          callee_id = node.callee
          return "" unless callee_id
          callee = @arena[callee_id]

          # Handle type-reflection and annotation helpers
          if callee.is_a?(Frontend::MemberAccessNode)
            obj = @arena[callee.object]
            member = intern_name(callee.member)

            # Basic support for annotation queries:
            #   @type.annotation(Foo)
            #   @type.annotations(Foo)
            #   ivar.annotation(Foo)   (where ivar is a macro variable name)
            #
            # Это делает только одно: отвечает на вопрос "есть ли такая
            # аннотация?", возвращая "1" если да и "" если нет. Этого
            # достаточно для truthiness в условиях if/unless. Детальный доступ
            # по индексам/ключам пока не реализуем.
            if member == "annotation" || member == "annotations"
              # @type.annotation(Foo)
              if obj.is_a?(Frontend::InstanceVarNode)
                ivar_name = intern_name(obj.name)
                if ivar_name == "@type" && context.owner_type
                  class_symbol = context.owner_type.as(ClassSymbol)

                  filter_name = nil
                  if arg0_id = node.args[0]?
                    filter_name = annotation_type_full_name(arg0_id)
                  end

                  matching = if filter_name
                               class_symbol.annotations.select { |info| info.full_name == filter_name }
                             else
                               class_symbol.annotations
                             end

                  return matching.empty? ? "" : "1"
                end

                # Любые другие instance var (не @type) пока не поддерживаем.
                return ""
              end

              # ivar.annotation(Foo) где ivar — макро-переменная с именем
              # инстанс-поля (взятым из @type.instance_vars).
              if obj.is_a?(Frontend::IdentifierNode) && context.owner_type
                id_name = Frontend.node_literal_string(obj) || ""
                macro_val = macro_variable_value(id_name, context)
                base_name = macro_val ? macro_val.to_macro_output : ""
                if base_name.empty?
                  return ""
                end

                class_symbol = context.owner_type.as(ClassSymbol)

                filter_name = nil
                if arg0_id = node.args[0]?
                  filter_name = annotation_type_full_name(arg0_id)
                end

                infos = class_symbol.ivar_annotations[base_name]? || [] of AnnotationInfo
                matching = if filter_name
                             infos.select { |info| info.full_name == filter_name }
                           else
                             infos
                           end

                return matching.empty? ? "" : "1"
              end

              # Остальные приёмники для .annotation/.annotations пока не
              # интерпретируем.
              return ""
            end

            # Support @type.overrides?(BaseType, "method") in a lightweight way
            # by checking whether the current owner type defines a method with
            # the given name in its own scope. This approximates the original
            # semantics enough for macros like @type.overrides?(Reference,
            # "inspect") and @type.overrides?(Struct, "inspect").
            if obj.is_a?(Frontend::InstanceVarNode)
              name = intern_name(obj.name)
              if name == "@type" && context.owner_type && member == "overrides?"
                class_symbol = context.owner_type.as(ClassSymbol)

                # Arguments: (base_type, method_name) or just (method_name)
                method_name = nil
                if node.args.size >= 2
                  method_name = evaluate_expression(node.args[1], context)
                elsif node.args.size == 1
                  method_name = evaluate_expression(node.args[0], context)
                end

                if method_name && !method_name.empty?
                  if sym = class_symbol.scope.lookup(method_name)
                    if sym.is_a?(MethodSymbol) || sym.is_a?(OverloadSetSymbol)
                      return "1"
                    end
                  end
                end

                # No matching method found on this type
                return ""
              end
            end

            # @type.name(...) / @type.size
            if obj.is_a?(Frontend::InstanceVarNode)
              name = intern_name(obj.name)
              if name == "@type" && context.owner_type
                class_symbol = context.owner_type.as(ClassSymbol)

                case member
                when "constant"
                  if arg = node.args[0]?
                    if members = class_symbol.enum_members
                      key = evaluate_to_macro_value(arg, context).to_id
                      if value = members[key]?
                        return value.to_s
                      end
                    end
                  end
                  return ""
                when "name"
                  # @type.name returns the full type name with generic parameters by default.
                  # @type.name(generic_args: false) strips generic parameters.
                  #
                  # Example: for `class Foo(T, U)`:
                  #   @type.name                      → "Foo(T, U)"
                  #   @type.name(generic_args: true)  → "Foo(T, U)"
                  #   @type.name(generic_args: false) → "Foo"
                  include_generic_args = true
                  if named_args = node.named_args
                    named_args.each do |named_arg|
                      arg_name = intern_name(named_arg.name)
                      next unless arg_name == "generic_args"

                      value_str = evaluate_expression(named_arg.value, context)
                      include_generic_args = (value_str != "false")
                    end
                  end

                  base_name = class_symbol.name
                  type_params = class_symbol.type_parameters

                  if include_generic_args && type_params && !type_params.empty?
                    # Construct full name with type parameters: Foo(T, U)
                    return "#{base_name}(#{type_params.join(", ")})"
                  else
                    # Return base name without generic parameters
                    return base_name
                  end
                when "size"
                  # Approximate @type.size for tuples/named tuples by counting
                  # concrete type args in the type name; otherwise fall back
                  # to the number of generic type parameters.
                  if (tuple_size = macro_tuple_size_from_type_name(class_symbol.name))
                    return tuple_size.to_s
                  end
                  type_params = class_symbol.type_parameters
                  return (type_params ? type_params.size : 0).to_s
                when "methods"
                  # Phase 87B-4B: @type.methods - return list of method names
                  # Returns array-like string for use in for-loops
                  return class_symbol.methods.join(", ")
                when "has_method?"
                  # Phase 87B-4B: @type.has_method?("name") - check if method exists
                  if arg0_id = node.args[0]?
                    method_name = evaluate_expression(arg0_id, context)
                    # Strip quotes if present
                    if method_name.starts_with?('"') && method_name.ends_with?('"')
                      method_name = method_name[1..-2]
                    end
                    return class_symbol.has_method?(method_name) ? "true" : ""
                  end
                  return ""
                when "superclass"
                  # Phase 87B-4B: @type.superclass - return superclass name
                  if sc = class_symbol.superclass_name
                    return sc
                  end
                  return ""
                when "class?"
                  # @type.class? - true if this is a class (not struct/module/enum)
                  return class_symbol.is_struct? || class_symbol.is_module? ? "false" : "true"
                when "struct?"
                  # @type.struct? - true if this is a struct
                  return class_symbol.is_struct? ? "true" : ""
                when "module?"
                  # Modules use a ClassSymbol projection in the HIR context API.
                  return class_symbol.is_module? ? "true" : "false"
                when "abstract?"
                  # @type.abstract? - check if class is abstract
                  # TODO: track abstract flag in ClassSymbol
                  return ""
                end
              end
            end

            # Handle ivar.type.nilable?() - check if type is nilable
            if member == "nilable?"
              # Check if obj is itself a member access (ivar.type)
              if obj.is_a?(Frontend::MemberAccessNode)
                inner_obj = @arena[obj.object]
                inner_member = intern_name(obj.member)
                if inner_member == "type" && inner_obj.is_a?(Frontend::IdentifierNode)
                  var_name = Frontend.node_literal_string(inner_obj) || ""
                  if macro_val = macro_variable_value(var_name, context)
                    ivar_name = macro_val.to_macro_output
                    if !ivar_name.empty? && context.owner_type
                      class_symbol = context.owner_type.not_nil!
                      if ivar_info = class_symbol.get_instance_var_info(ivar_name)
                        return ivar_info.nilable? ? "true" : ""
                      end
                    end
                  end
                end
              end
            end

            # Fallback to member access evaluation (handles .id, .stringify, etc.)
            return evaluate_member_access_expression(callee, context)
          elsif callee.is_a?(Frontend::IdentifierNode)
            name = source_backed_literal_string(callee_id, callee) || ""
            if ascii_bytes_eq?(name, "flag?") || ascii_bytes_eq?(name, "flag")
              return evaluate_flag_call(node, context)
            end
          end

          ""
        end

        private def evaluate_flag_call_bool(node : Frontend::CallNode, context : Context) : Bool
          return false if node.args.empty?

          arg_id = node.args.unsafe_fetch(0)
          raw_value = evaluate_expression(arg_id, context)
          flag_name = raw_value.strip
          if flag_name.starts_with?(":")
            flag_name = flag_name[1..-1]
          end
          if flag_name.starts_with?("\"") && flag_name.ends_with?("\"")
            flag_name = flag_name[1...-1]
          end

          context.flag?(flag_name)
        end

        private def evaluate_flag_call(node : Frontend::CallNode, context : Context) : String
          evaluate_flag_call_bool(node, context) ? "true" : ""
        end

        # Build a fully-qualified annotation type name from its expression,
        # mirroring the behavior used when collecting AnnotationInfo. Handles
        # simple identifiers and nested PathNode chains such as
        # JSON::Serializable::Options.
        private def annotation_type_full_name(expr_id : ExprId) : String
          node = @arena[expr_id]

          case node
          when Frontend::IdentifierNode
            intern_name(node.name)
          when Frontend::PathNode
            parts = [] of String
            current_id = expr_id

            while true
              current = @arena[current_id]
              case current
              when Frontend::PathNode
                right_id = current.right
                right_name = annotation_type_full_name(right_id)
                parts << right_name unless right_name.empty?

                if left_id = current.left
                  current_id = left_id
                else
                  break
                end
              when Frontend::IdentifierNode
                parts << intern_name(current.name)
                break
              else
                literal = Frontend.node_literal_string(current)
                parts << literal if literal
                break
              end
            end

            parts.reverse.join("::")
          else
            Frontend.node_literal_string(node) || ""
          end
        end

        private def fresh_macro_var_name(base : String) : String
          sanitized = String.build do |builder|
            base.each_char do |ch|
              if ch.alphanumeric? || ch == '_'
                builder << ch
              else
                builder << '_'
              end
            end
          end

          sanitized = "tmp" if sanitized.empty?
          sanitized = "_#{sanitized}" if sanitized[0].number?

          @macro_var_counter += 1
          "__macro_#{sanitized}_#{@macro_var_counter}"
        end

        # Phase 87B-3: Control Flow Methods
        # ====================================

        # Evaluate condition expression to boolean (Crystal truthiness)
        # Returns {Bool, Context} where Context may have new bindings from assignment
        # CRITICAL: false/nil/Nop are falsy. For other expressions we fall back
        # to evaluating them to a string and treating empty string, "false" and
        # "nil" as falsy; everything else is truthy. This keeps semantics close
        # to Crystal while allowing graceful degradation when we cannot fully
        # interpret an expression.
        private def evaluate_condition(expr_id : ExprId, context : Context) : {Bool, Context}
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] condition enter expr=#{expr_id.index}"
          end
          node = node_for_expr?(expr_id)
          return {false, context} unless node
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] condition node expr=#{expr_id.index} kind=#{Frontend.node_kind(node).value}"
          end

          if node.is_a?(Frontend::MacroExpressionNode) || node.is_a?(Frontend::GroupingNode)
            return evaluate_condition(node.expression, context)
          end

          # A Begin in condition position is an expression: its final MacroValue
          # determines truthiness. Sending it through evaluate_expression would
          # execute it as a statement sequence and lose that value.
          if node.is_a?(Frontend::BeginNode)
            value = evaluate_to_macro_value(expr_id, context)
            return {value.truthy?, context}
          end

          # Handle assignment in condition: {% if ann = expr %}
          # This binds the variable and checks truthiness of the assigned value
          if node.is_a?(Frontend::AssignNode)
            target = node_for_expr?(node.target)
            return {false, context} unless target
            if target.is_a?(Frontend::IdentifierNode)
              value = evaluate_to_macro_value(expr_id, context)
              return {value.truthy?, context}
            end
          end

          if node.is_a?(Frontend::UnaryNode)
            op = String.new(node.operator)
            if op == "!"
              inner_result, inner_context = evaluate_condition(node.operand, context)
              return {!inner_result, inner_context}
            end
          end

          if node.is_a?(Frontend::IsANode)
            return {evaluate_to_macro_value(expr_id, context).truthy?, context}
          end

          # Handle boolean connectives && / || at the AST level so we can
          # compose more precise conditions from simpler ones.
          if node.is_a?(Frontend::BinaryNode)
            op = String.new(node.operator)

            case op
            when "&&"
              left_result, left_ctx = evaluate_condition(node.left, context)
              return {false, context} unless left_result
              return evaluate_condition(node.right, left_ctx)
            when "||"
              left_result, left_ctx = evaluate_condition(node.left, context)
              return {true, left_ctx} if left_result
              return evaluate_condition(node.right, context)
            when "==", "!="
              # ASTNode equality is structural (node class, number kind,
              # elementwise collections). The Int64/string-to_i shortcuts below
              # are kind-blind (`1_i32 == 1_i64`, `1.id == 1`), so equality
              # always goes through the macro value.
              left_value = evaluate_to_macro_value(node.left, context)
              right_value = evaluate_to_macro_value(node.right, context)
              return {left_value.call_method(op, [right_value], nil).truthy?, context}
            else
              # Lightweight numeric ordering support (i > 0, i <= n, etc.).
              left_number = macro_condition_number_value(node.left, context)
              right_number = macro_condition_number_value(node.right, context)
              if left_number && right_number
                result = case op
                         when ">"  then left_number > right_number
                         when ">=" then left_number >= right_number
                         when "<"  then left_number < right_number
                         when "<=" then left_number <= right_number
                         else           false
                         end
                return {result, context}
              end

              left_val = evaluate_expression(node.left, context)
              right_val = evaluate_expression(node.right, context)
              if (left_int = left_val.to_i?) && (right_int = right_val.to_i?)
                result = case op
                         when ">"  then left_int > right_int
                         when ">=" then left_int >= right_int
                         when "<"  then left_int < right_int
                         when "<=" then left_int <= right_int
                         else           false
                         end
                return {result, context}
              end
            end
          end

          if ENV["DEBUG_MACRO_CALL_COND"]? && node.is_a?(Frontend::CallNode)
            callee = @arena[node.callee]
            callee_literal = Frontend.node_literal_string(callee)
            STDERR.puts "[MACRO_COND] call callee=#{callee.class} literal=#{callee_literal.inspect} args=#{node.args.size}"
            node.args.each_with_index do |arg, idx|
              arg_node = @arena[arg]
              STDERR.puts "[MACRO_COND]   arg#{idx}=#{arg_node.class} literal=#{Frontend.node_literal_string(arg_node).inspect}"
              if arg_node.is_a?(Frontend::CallNode)
                inner_callee = @arena[arg_node.callee]
                inner_lit = Frontend.node_literal_string(inner_callee)
                STDERR.puts "[MACRO_COND]     inner callee=#{inner_callee.class} literal=#{inner_lit.inspect} args=#{arg_node.args.size}"
                if inner_callee.is_a?(Frontend::MemberAccessNode)
                  STDERR.puts "[MACRO_COND]     inner member=#{intern_name(inner_callee.member)}"
                  inner_obj = @arena[inner_callee.object]
                  STDERR.puts "[MACRO_COND]     inner object=#{inner_obj.class} literal=#{Frontend.node_literal_string(inner_obj).inspect}"
                end
              end
            end
          end

          if node.is_a?(Frontend::CallNode)
            value = evaluate_to_macro_value(expr_id, context)
            return {value.truthy?, context}
          end

          # Treat identifier conditions based on the bound macro variable value,
          # so constructs like `if ann` or `if flag` behave reasonably.
          if node.is_a?(Frontend::IdentifierNode)
            name = Frontend.node_literal_string(node)
            if name && (macro_val = macro_variable_value(name, context))
              if ENV["DEBUG_MACRO_IDENT_COND"]?
                STDERR.puts "[MACRO_IDENT_COND] name=#{name} class=#{macro_val.class} class_name=#{macro_val.class_name} truthy=#{macro_val.truthy?} value=#{macro_val.to_macro_output.inspect}"
              end
              # Use MacroValue.truthy? for proper Crystal truthiness
              return {macro_val.truthy?, context}
            else
              if ENV["DEBUG_MACRO_IDENT_COND"]? && name
                STDERR.puts "[MACRO_IDENT_COND] name=#{name} class=(missing) truthy=false value=nil"
              end
              # Unresolved constant-like names remain falsy here. A missing
              # lowercase macro variable raises in macro_variable_value.
              return {false, context}
            end
          end

          case Frontend.node_kind(node)
          when .bool?
            # Parse "true" or "false"
            literal = Frontend.node_literal_string(node)
            if literal
              return {false, context} if literal == "false"
              return {true, context} # "true"
            end
            # Default to true if it's a bool node without literal (shouldn't happen)
            return {true, context}
          when Frontend::NodeKind::Nil
            # nil is falsy
            return {false, context}
          else
            # Fallback: evaluate expression to a string and apply Crystal-like
            # truthiness. Unsupported expressions tend to evaluate to empty
            # string, which we treat as falsy, avoiding spurious "true".
            value = evaluate_expression(expr_id, context)
            result = !(value.empty? || value == "false" || value == "nil")
            return {result, context}
          end
        end

        private def macro_condition_number_value(expr_id : ExprId, context : Context) : Int64?
          node = node_for_expr?(expr_id)
          return nil unless node
          case node
          when Frontend::MacroExpressionNode
            macro_condition_number_value(node.expression, context)
          when Frontend::GroupingNode
            macro_condition_number_value(node.expression, context)
          when Frontend::CallNode
            if cmp = macro_compare_versions_call_value(node, context)
              return cmp
            end
            value = evaluate_to_macro_value(expr_id, context)
            return value.to_i if value.is_a?(MacroNumberValue)
            nil
          when Frontend::IdentifierNode
            name = Frontend.node_literal_string(node)
            if name && (value = macro_variable_value(name, context))
              return value.to_i if value.is_a?(MacroNumberValue)
            end
            nil
          else
            case Frontend.node_kind(node)
            when .number?
              literal = Frontend.node_literal_string(node)
              literal.try(&.to_i64?)
            else
              nil
            end
          end
        end

        private def macro_compare_versions_call_value(node : Frontend::CallNode, context : Context) : Int64?
          return nil unless node.args.size == 2
          callee_id = node.callee
          return nil unless callee_id
          callee = @arena[callee_id]
          return nil unless callee.is_a?(Frontend::IdentifierNode)
          direct_name = source_backed_literal_string(callee_id, callee)
          return nil unless ascii_bytes_eq?(direct_name, "compare_versions")

          first = macro_id(evaluate_to_macro_value(node.args[0], context).to_id)
          second = macro_id(evaluate_to_macro_value(node.args[1], context).to_id)
          compare_macro_version_strings(first, second)
        end

        private def path_to_string(node : Frontend::PathNode, preserve_root : Bool = false) : String
          parts = [] of String
          current = node
          loop do
            right_node = @arena[current.right]
            parts << (Frontend.node_literal_string(right_node) || "")
            if left_id = current.left
              left_node = @arena[left_id]
              if left_node.is_a?(Frontend::PathNode)
                current = left_node
              else
                parts << (Frontend.node_literal_string(left_node) || "")
                break
              end
            else
              break
            end
          end
          name = parts.reverse.join("::")
          preserve_root && current.left.nil? ? "::#{name}" : name
        end

        # Find matching {% end %} for given {% if %} or {% for %}
        # Handles nested control flow via depth tracking
        private def find_matching_end(pieces : Array(MacroPiece), start_index : Int32) : Int32
          depth = 1
          index = start_index + 1

          while index < pieces.size
            piece = pieces.unsafe_fetch(index)

            case piece.kind
            when .control_start?
              # Nested control structure
              depth += 1
            when .control_end?
              depth -= 1
              return index if depth == 0
            end

            index += 1
          end

          # Missing {% end %} - emit error
          emit_error("Unmatched control flow block (missing {% end %})")
          return pieces.size # Return end of array (graceful degradation)
        end

        # Find next {% elsif %} / {% else %} / {% end %} at same depth
        private def find_next_branch_or_end(
          pieces : Array(MacroPiece),
          start : Int32,
          end_limit : Int32,
        ) : Int32
          depth = 0
          index = start

          while index <= end_limit
            piece = pieces.unsafe_fetch(index)

            case piece.kind
            when .control_start?
              depth += 1
            when .control_end?
              return index if depth == 0
              depth -= 1
            when .control_else_if?, .control_else?
              return index if depth == 0
            end

            index += 1
          end

          return end_limit
        end

        # Evaluate pieces in given range [start, end_index] inclusive
        # Handles nested control flow recursively
        private def evaluate_pieces_range(
          pieces : Array(MacroPiece),
          start : Int32,
          end_index : Int32,
          context : Context,
        ) : String
          String.build do |str|
            index = start
            source = @macro_source
            prev_span_end : Int32? = nil

            while index <= end_index && index < pieces.size
              piece = pieces.unsafe_fetch(index)
              span = source ? piece.span : nil
              if source && span && prev_span_end
                gap = span.start_offset - prev_span_end
                if gap > 0 && prev_span_end < source.bytesize
                  length = gap
                  if prev_span_end + length > source.bytesize
                    length = source.bytesize - prev_span_end
                  end
                  gap_slice = source.byte_slice(prev_span_end, length)
                  str << gap_slice if ascii_whitespace_gap?(gap_slice)
                end
              end

              case piece.kind
              when .text?
                if text = macro_piece_text(piece)
                  str << text
                end
                index += 1
              when .expression?
                if expr_id = piece.expr
                  if value = evaluate_macro_expression_piece(expr_id, context)
                    str << value
                  end
                end
                index += 1
              when .macro_var?
                if name = piece.macro_var_name
                  value = context.macro_var(name)
                  unless value
                    fresh = fresh_macro_var_name(name)
                    context.set_macro_var(name, fresh)
                    value = fresh
                  end
                  str << value
                end
                index += 1
              when .control_start?
                # Nested control flow
                keyword = piece.control_keyword

                if keyword == "if" || keyword == "unless"
                  output_part, new_index = evaluate_if_block(pieces, index, context)
                  str << output_part
                  index = new_index
                elsif keyword == "for"
                  output_part, new_index = evaluate_for_block(pieces, index, context)
                  str << output_part
                  index = new_index
                elsif keyword == "begin"
                  output_part, new_index = evaluate_begin_block(pieces, index, context)
                  str << output_part
                  index = new_index
                else
                  index += 1
                end
              else
                # Skip control flow markers (elsif, else, end)
                index += 1
              end
              prev_span_end = span.end_offset if source && span
            end
          end
        end

        # Evaluate {% begin %} ... {% end %} block
        # Returns {output, next_index} where next_index points AFTER {% end %}
        private def evaluate_begin_block(
          pieces : Array(MacroPiece),
          start_index : Int32,
          context : Context,
        ) : {String, Int32}
          end_index = find_matching_end(pieces, start_index)
          output = evaluate_pieces_range(pieces, start_index + 1, end_index - 1, context)
          {output, end_index + 1}
        end

        # Evaluate {% if %} / {% elsif %} / {% else %} / {% end %} structure
        # Returns {output, next_index} where next_index points AFTER {% end %}
        private def evaluate_if_block(
          pieces : Array(MacroPiece),
          start_index : Int32,
          context : Context,
        ) : {String, Int32}
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] enter start=#{start_index} pieces=#{pieces.size}"
          end
          # Get condition from start piece
          start_piece = pieces.unsafe_fetch(start_index)
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] after_start_piece start=#{start_index} kind=#{start_piece.kind.value} keyword=#{start_piece.control_keyword}"
          end
          condition_expr = start_piece.expr
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            expr_id = condition_expr ? condition_expr.index : -1
            STDERR.puts "[MACRO_IF_PHASE] condition_expr start=#{start_index} expr=#{expr_id}"
          end

          unless condition_expr
            emit_error("Missing condition in {% if %} block")
            end_index = find_matching_end(pieces, start_index)
            if ENV["DEBUG_MACRO_IF_PHASE"]?
              STDERR.puts "[MACRO_IF_PHASE] missing_condition end=#{end_index}"
            end
            return {"", end_index + 1}
          end

          # Evaluate condition (may bind new variables via assignment)
          condition_result, body_context = evaluate_condition(condition_expr, context)
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] after_condition start=#{start_index} result=#{condition_result}"
          end
          if start_piece.control_keyword == "unless"
            condition_result = !condition_result
            if ENV["DEBUG_MACRO_IF_PHASE"]?
              STDERR.puts "[MACRO_IF_PHASE] after_unless_flip start=#{start_index} result=#{condition_result}"
            end
          end

          # Find matching end
          end_index = find_matching_end(pieces, start_index)
          if ENV["DEBUG_MACRO_IF_PHASE"]?
            STDERR.puts "[MACRO_IF_PHASE] after_find_end start=#{start_index} end=#{end_index}"
          end

          if condition_result
            # Condition is true - evaluate if body with potentially updated context
            next_branch = find_next_branch_or_end(pieces, start_index + 1, end_index)
            if ENV["DEBUG_MACRO_IF_PHASE"]?
              STDERR.puts "[MACRO_IF_PHASE] true_branch start=#{start_index} next=#{next_branch}"
            end

            # Evaluate range [start_index+1, next_branch-1] with body_context
            output = evaluate_pieces_range(pieces, start_index + 1, next_branch - 1, body_context)
            if ENV["DEBUG_MACRO_IF_PHASE"]?
              STDERR.puts "[MACRO_IF_PHASE] true_done start=#{start_index} bytes=#{output.bytesize}"
            end

            return {output, end_index + 1}
          else
            # Condition is false - search for {% elsif %} or {% else %}
            current = start_index + 1
            depth = 0
            if ENV["DEBUG_MACRO_IF_PHASE"]?
              STDERR.puts "[MACRO_IF_PHASE] false_scan start=#{start_index} current=#{current} end=#{end_index}"
            end

            while current < end_index
              piece = pieces.unsafe_fetch(current)
              if ENV["DEBUG_MACRO_IF_PHASE"]?
                STDERR.puts "[MACRO_IF_PHASE] false_scan_piece current=#{current} kind=#{piece.kind.value} depth=#{depth}"
              end

              case piece.kind
              when .control_start?
                depth += 1
              when .control_end?
                depth -= 1 if depth > 0
              when .control_else_if?
                if depth == 0
                  # Evaluate elsif condition
                  elsif_cond = piece.expr

                  if elsif_cond
                    elsif_result, elsif_ctx = evaluate_condition(elsif_cond, context)
                    if elsif_result
                      # Found true branch
                      next_branch = find_next_branch_or_end(pieces, current + 1, end_index)
                      if ENV["DEBUG_MACRO_IF_PHASE"]?
                        STDERR.puts "[MACRO_IF_PHASE] elsif_true current=#{current} next=#{next_branch}"
                      end
                      output = evaluate_pieces_range(pieces, current + 1, next_branch - 1, elsif_ctx)
                      if ENV["DEBUG_MACRO_IF_PHASE"]?
                        STDERR.puts "[MACRO_IF_PHASE] elsif_done current=#{current} bytes=#{output.bytesize}"
                      end
                      return {output, end_index + 1}
                    end
                  end
                end
              when .control_else?
                if depth == 0
                  # No conditions matched, use else
                  if ENV["DEBUG_MACRO_IF_PHASE"]?
                    STDERR.puts "[MACRO_IF_PHASE] else_branch current=#{current}"
                  end
                  output = evaluate_pieces_range(pieces, current + 1, end_index - 1, context)
                  if ENV["DEBUG_MACRO_IF_PHASE"]?
                    STDERR.puts "[MACRO_IF_PHASE] else_done current=#{current} bytes=#{output.bytesize}"
                  end
                  return {output, end_index + 1}
                end
              end

              current += 1
            end

            # No branch matched, return empty
            if ENV["DEBUG_MACRO_IF_PHASE"]?
              STDERR.puts "[MACRO_IF_PHASE] no_branch start=#{start_index}"
            end
            return {"", end_index + 1}
          end
        end

        # Evaluate {% for VAR in ARRAY %} loop
        # Phase 87B-3: ArrayLiteral only (ranges deferred to Phase 87B-4)
        # Extended: supports a simple subset of type-reflection loops such as
        #   {% for ivar, i in @type.instance_vars %}
        # Returns {output, next_index} where next_index points AFTER {% end %}
        private def evaluate_for_block(
          pieces : Array(MacroPiece),
          start_index : Int32,
          context : Context,
        ) : {String, Int32}
          # Get loop metadata
          start_piece = pieces.unsafe_fetch(start_index)
          iter_vars = start_piece.iter_vars
          iterable_expr = start_piece.iterable

          unless iter_vars && iterable_expr
            emit_error("Missing loop variable or iterable in {% for %} block")
            end_index = find_matching_end(pieces, start_index)
            return {"", end_index + 1}
          end

          # Sequences bind value and index. Mapping entries also bind a key.
          value_var = iter_vars[0]?
          index_var = iter_vars[1]?
          unless value_var
            emit_error("Missing loop variable in {% for %} block")
            end_index = find_matching_end(pieces, start_index)
            return {"", end_index + 1}
          end

          elem_values = evaluate_iterable_to_macro_values(iterable_expr, context)

          # Handle error case
          unless elem_values
            end_index = find_matching_end(pieces, start_index)
            return {"", end_index + 1}
          end

          # Find loop body range
          end_index = find_matching_end(pieces, start_index)
          body_start = start_index + 1
          body_end = end_index - 1

          # Iterate over MacroValue elements
          if ENV["DEBUG_MACRO_FOR"]? && value_var == "property"
            elem_values.each_with_index do |elem_value, idx|
              STDERR.puts "[MACRO_FOR] var=#{value_var} idx=#{idx} type=#{elem_value.class_name} value=#{elem_value.to_macro_output.inspect}"
            end
          end
          output = String.build do |str|
            elem_values.each_with_index do |elem_value, idx|
              if elem_value.is_a?(MacroForEntry)
                loop_context = context.with_for_entry(iter_vars, elem_value, idx)
              elsif index_var
                # Array iteration with index variable
                loop_context = context.with_variable(value_var, elem_value)
                loop_context = loop_context.with_variable(index_var, MacroNumberValue.new(idx.to_i64))
              else
                loop_context = context.with_variable(value_var, elem_value)
              end
              body_output = evaluate_pieces_range(pieces, body_start, body_end, loop_context)
              str << body_output
            end
          end

          return {output, end_index + 1}
        end

        # Resolve the iterable as a macro value before deciding how to bind
        # entries. Constants, locals, and expressions share the same contract.
        private def evaluate_iterable_to_macro_values(location : ExprId, context : Context) : Array(MacroValue)?
          if values = macro_value_to_iterable(evaluate_to_macro_value(location, context), context)
            return values
          end

          emit_error("For loop requires an array, hash, tuple, named tuple, or range", location)
          nil
        end

        private def macro_value_to_iterable(value : MacroValue, context : Context) : Array(MacroValue)?
          case value
          when MacroRangeValue
            expand_macro_range(value, context)
          when MacroArrayValue
            value.elements
          when MacroTupleValue
            value.elements
          when MacroHashValue
            value.entries.map do |key, entry_value|
              MacroForEntry.new(key, entry_value).as(MacroValue)
            end
          when MacroNamedTupleValue
            value.entries.map do |key_name, entry_value|
              key = MacroIdValue.new(key_name).as(MacroValue)
              MacroForEntry.new(key, entry_value).as(MacroValue)
            end
          when MacroTypeValue
            value.tuple_iteration_values
          else
            nil
          end
        end

        private def evaluate_type_reflection_collection_value(
          node : Frontend::MemberAccessNode,
          context : Context,
        ) : MacroValue?
          obj = @arena[node.object]
          member = intern_name(node.member)
          if obj.is_a?(Frontend::InstanceVarNode)
            ivar_name = intern_name(obj.name)
            if ivar_name == "@type"
              return reflection_collection_for_symbol(context.owner_type, member)
            end
          end

          reflection_collection_for_symbol(resolve_named_type_symbol(obj, context), member)
        end

        private def reflection_collection_for_symbol(symbol : Symbol?, member : String) : MacroValue?
          case symbol
          when ClassSymbol
            case member
            when "instance_vars"
              MacroArrayValue.new(symbol.instance_var_infos.map do |ivar_name, info|
                MacroMetaVarValue.new(ivar_name, info, symbol).as(MacroValue)
              end)
            when "methods"
              MacroArrayValue.new(symbol.methods.map { |method_name| MacroIdValue.new(method_name).as(MacroValue) })
            when "constants"
              if members = symbol.enum_members
                MacroArrayValue.new(members.keys.map { |key| MacroIdValue.new(key).as(MacroValue) })
              else
                constants_for_scope(symbol.scope)
              end
            else
              nil
            end
          when EnumSymbol
            case member
            when "constants"
              MacroArrayValue.new(symbol.members.keys.map { |member_name| MacroIdValue.new(member_name).as(MacroValue) })
            else
              nil
            end
          when ModuleSymbol
            case member
            when "constants"
              constants_for_scope(symbol.scope)
            else
              nil
            end
          else
            nil
          end
        end

        private def constants_for_scope(scope : SymbolTable) : MacroArrayValue
          values = [] of MacroValue
          scope.each_local_symbol do |symbol_name, symbol|
            values << MacroIdValue.new(symbol_name).as(MacroValue) if symbol.is_a?(ConstantSymbol)
          end
          MacroArrayValue.new(values)
        end

        private def resolve_named_type_symbol(node, context : Context) : Symbol?
          table = @symbol_table
          return nil unless table

          name = case node
                 when Frontend::IdentifierNode
                   Frontend.node_literal_string(node)
                 when Frontend::ConstantNode
                   Frontend.node_literal_string(node)
                 when Frontend::PathNode
                   path_to_string(node)
                 else
                   nil
                 end
          return nil if name.nil? || name.empty?

          if name.includes?("::")
            segments = name.split("::").reject(&.empty?)
            if owner = context.owner_type
              if symbol = resolve_path_symbol_in_table(owner.scope, segments)
                return symbol
              end
            end

            if symbol = resolve_path_symbol_in_table(table, segments)
              return symbol
            end
          end

          if owner = context.owner_type
            if symbol = owner.scope.lookup(name)
              return symbol
            end
          end

          table.lookup(name)
        end

        private def resolve_scoped_macro_value(name : String, context : Context, resolve_types : Bool = true) : MacroValue?
          return nil if name.empty?

          if !name.starts_with?("::") && (substituted = substitute_macro_path_head(name, context))
            if value = resolve_scoped_macro_value(substituted, context, resolve_types)
              return value
            end
          end

          if !name.starts_with?("::") && (scope = context.scope)
            if value = resolve_path_macro_value_in_table(scope, name, context)
              return value
            end
            if symbol = scope.lookup(name)
              if value = macro_value_for_symbol(symbol, context)
                return value
              end
            end
          end

          if table = @symbol_table
            if value = resolve_path_macro_value_in_table(table, name, context)
              return value
            end
            if symbol = table.lookup(name)
              if value = macro_value_for_symbol(symbol, context)
                return value
              end
            end
          end

          # Without a semantic symbol table (HIR lowering), constant values come
          # from the owner-supplied `constant_value_resolver`.
          if value = @constant_value_resolver.try(&.call(name))
            return value
          end

          # Original interpreter visit(Path): a path naming a type evaluates to
          # a TypeNode. Without this, a bare `Bool` became MacroId("Bool") and
          # `T == Bool` compared a TypeNode with a MacroId (always false).
          if resolve_types && constant_like_name?(name.lchop("::"))
            if value = @type_value_resolver.try(&.call(name))
              return value
            end
          end

          builtin_scoped_macro_value(name)
        end

        private def substitute_macro_path_head(name : String, context : Context) : String?
          normalized = name.starts_with?("::") ? name[2..] : name
          return nil unless normalized.includes?("::")

          segments = normalized.split("::").reject(&.empty?)
          return nil if segments.size < 2

          head = segments.first
          macro_head = macro_variable_value(head, context)
          return nil unless macro_head

          substituted_head = macro_head.to_macro_output
          return nil if substituted_head.empty? || substituted_head == head

          replaced = ([substituted_head] + segments[1..]).join("::")
          name.starts_with?("::") ? "::#{replaced}" : replaced
        end

        private def builtin_scoped_macro_value(name : String) : MacroValue?
          normalized = name.starts_with?("::") ? name[2..] : name

          case normalized
          when "Crystal::VERSION"
            MacroStringValue.new(::Crystal::VERSION)
          when "Crystal::LLVM_VERSION"
            MacroStringValue.new(::Crystal::LLVM_VERSION)
          else
            nil
          end
        end

        private def resolve_path_macro_value_in_table(table : SymbolTable, name : String, context : Context) : MacroValue?
          return nil unless name.includes?("::")

          segments = name.split("::").reject(&.empty?)
          return nil if segments.empty?

          symbol = resolve_path_symbol_in_table(table, segments)
          return nil unless symbol

          macro_value_for_symbol(symbol, context)
        end

        private def resolve_path_symbol_in_table(table : SymbolTable, segments : Array(String)) : Symbol?
          current_table = table
          symbol : Symbol? = nil

          segments.each_with_index do |segment, index|
            symbol = current_table.lookup(segment)
            return nil unless symbol

            next if index == segments.size - 1

            current_table = case symbol
                            when ClassSymbol
                              symbol.scope
                            when ModuleSymbol
                              symbol.scope
                            when EnumSymbol
                              symbol.scope
                            else
                              return nil
                            end
          end

          symbol
        end

        private def macro_value_for_symbol(symbol : Symbol, context : Context) : MacroValue?
          case symbol
          when ConstantSymbol
            evaluate_to_macro_value(symbol.value, context)
          when AliasSymbol
            MacroIdValue.new(symbol.target)
          when ClassSymbol, ModuleSymbol, EnumSymbol
            MacroIdValue.new(symbol.name)
          else
            nil
          end
        end

        private def constant_like_name?(name : String) : Bool
          return false if name.empty?
          first = name.byte_at(0)
          (first >= 'A'.ord.to_u8 && first <= 'Z'.ord.to_u8) || name.starts_with?("__")
        end

        # Evaluate @type.instance_vars or @type.methods to array of MacroValue
        private def evaluate_member_iterable(node : Frontend::MemberAccessNode, context : Context) : Array(MacroValue)?
          obj = node.object
          unless obj.is_a?(Frontend::InstanceVarNode)
            emit_error("For loop member access must be on @type")
            return nil
          end

          ivar_name = intern_name(obj.name)
          unless ivar_name == "@type" && context.owner_type
            emit_error("For loop member access requires @type with owner context")
            return nil
          end

          class_symbol = context.owner_type.not_nil!
          member = intern_name(node.member)

          case member
          when "instance_vars"
            # Return MacroMetaVarValue for each instance variable
            class_symbol.instance_var_infos.map do |ivar_name, info|
              MacroMetaVarValue.new(ivar_name, info, class_symbol).as(MacroValue)
            end
          when "methods"
            # Return MacroIdValue for each method name
            class_symbol.methods.map { |m| MacroIdValue.new(m).as(MacroValue) }
          else
            emit_error("Unsupported @type member in for-loop: #{member}")
            nil
          end
        end

        # Materialize bounded integer iteration only when requested.
        private def expand_macro_range(range : MacroRangeValue, context : Context) : Array(MacroValue)?
          start, finish = macro_range_bounds(range, context)
          unless start.is_a?(MacroNumberValue) && finish.is_a?(MacroNumberValue) &&
                 start.value.is_a?(Int64) && finish.value.is_a?(Int64)
            emit_error("Range bounds must be integers (got: #{start.to_macro_output}..#{finish.to_macro_output})")
            return nil
          end

          first = start.to_i
          last = finish.to_i
          exclusive = range.range.exclusive
          size = last.to_i128 - first + (exclusive ? 0 : 1)
          if size > MAX_RANGE_SIZE
            emit_error("Range too large: #{size} elements (max #{MAX_RANGE_SIZE})")
            return nil
          end
          return [] of MacroValue if size <= 0

          Array(MacroValue).new(size.to_i32) { |offset| MacroNumberValue.new(first + offset) }
        end

        # Phase 87B-4A: Expand range to array of string values
        # Returns Array(String) if successful, nil if error (diagnostic emitted)
        private def expand_range_to_strings(range_node : Frontend::RangeNode) : Array(String)?
          range_begin = range_node.begin_expr
          range_end = range_node.end_expr

          # Evaluate bounds to strings (use empty context for literals)
          empty_context = Context.new(flags: @flags)
          start_str = evaluate_expression(range_begin, empty_context)
          end_str = evaluate_expression(range_end, empty_context)

          # Parse to integers
          start_val = start_str.to_i?
          end_val = end_str.to_i?

          unless start_val && end_val
            emit_error("Range bounds must be integers in Phase 87B-4A (got: #{start_str}..#{end_str})")
            return nil
          end

          # Handle reverse ranges (Crystal behavior: empty)
          if start_val > end_val
            return [] of String
          end

          # Calculate size (helpers normalize RangeNode.exclusive semantics)
          exclusive = range_node.exclusive
          size = if exclusive
                   end_val - start_val
                 else
                   end_val - start_val + 1
                 end

          # Check size limit (prevent compilation DOS)
          if size > MAX_RANGE_SIZE
            emit_error("Range too large: #{size} elements (max #{MAX_RANGE_SIZE})")
            return nil
          end

          # Generate sequence
          result = [] of String
          current = start_val
          while current < end_val || (!exclusive && current == end_val)
            result << current.to_s
            current += 1
          end

          result
        end

        private def emit_error(message : String, location : ExprId? = nil)
          default_span = Frontend::Span.new(0, 0, 1, 1, 1, 1)
          span = default_span
          if location
            # Keep this guard scalar-only.  In generated self-host builds both
            # the direct arena index and the nullable `[]?` result can cross a
            # poisoned object ABI before Node#span is reached.  Check the
            # ExprId representation and arena bounds first, then dereference
            # only a proven-valid node.
            if !location.null_ptr? && !location.invalid?
              index = location.index
              if index >= 0 && index < @arena.size
                span = @arena[location].span
              end
            end
          end

          @diagnostics << Diagnostic.new(
            DiagnosticLevel::Error,
            "E4001", # Macro error codes start at E4xxx
            message,
            span,
            primary_node_id: location
          )
        end

        # Evaluate typeof(expr) - returns the type of an expression as a string
        # In macro context, we attempt to infer the type. For complex cases,
        # we emit a placeholder that the user can replace.
        private def evaluate_typeof_expression(node : Frontend::TypeofNode, context : Context) : String
          return "" if node.args.empty?

          # Get the first argument expression
          arg_id = node.args.first
          arg_node = @arena[arg_id]

          # Try to infer the type from the expression
          inferred_type = infer_expression_type(arg_node, context)

          if inferred_type
            # Return the inferred type name
            inferred_type
          else
            # Return typeof(...) as a placeholder - will be resolved at compile time
            "typeof(...)"
          end
        end

        # Evaluate sizeof(Type) - returns the size of a type
        # In macro context, we can return known sizes for primitive types,
        # or emit a placeholder for complex types.
        private def evaluate_sizeof_expression(node : Frontend::SizeofNode, context : Context) : String
          if node.instance
            raise MacroEvaluationError.new("can't execute InstanceSizeOf in a macro")
          end
          return "0" if node.args.empty?

          # Get the type argument
          arg_id = node.args.first
          arg_node = @arena[arg_id]

          # Try to get the type name
          type_name = get_type_name_from_node(arg_node)

          if type_name
            # Return known sizes for primitive types
            size = primitive_type_size(type_name)
            return size.to_s if size
          end

          # For unknown types, return placeholder
          "sizeof(...)"
        end

        # Evaluate alignof(Type) - returns the alignment of a type
        private def evaluate_alignof_expression(node : Frontend::AlignofNode, context : Context) : String
          return "0" if node.args.empty?

          # Get the type argument
          arg_id = node.args.first
          arg_node = @arena[arg_id]

          # Try to get the type name
          type_name = get_type_name_from_node(arg_node)

          if type_name
            # Return known alignments for primitive types (typically same as size for primitives)
            align = primitive_type_alignment(type_name)
            return align.to_s if align
          end

          # For unknown types, return placeholder
          "alignof(...)"
        end

        # Evaluate instance_alignof(Type) - returns alignment for instance of class type
        private def evaluate_instance_alignof_expression(node : Frontend::InstanceAlignofNode, context : Context) : String
          return "0" if node.args.empty?

          # Get the type argument
          arg_id = node.args.first
          arg_node = @arena[arg_id]

          # Try to get the type name
          type_name = get_type_name_from_node(arg_node)

          # Instance alignment is typically pointer alignment (8 bytes on 64-bit)
          if type_name
            # For class instances, return pointer alignment
            "8"
          else
            "instance_alignof(...)"
          end
        end

        # Attempt to infer the type of an expression for typeof()
        private def infer_expression_type(node, context : Context) : String?
          case node
          when Frontend::NumberNode
            # Infer numeric type from literal
            literal = Frontend.node_literal_string(node)
            return nil unless literal

            if literal.includes?(".")
              "Float64"
            elsif literal.ends_with?("_i8") || literal.ends_with?("i8")
              "Int8"
            elsif literal.ends_with?("_i16") || literal.ends_with?("i16")
              "Int16"
            elsif literal.ends_with?("_i32") || literal.ends_with?("i32")
              "Int32"
            elsif literal.ends_with?("_i64") || literal.ends_with?("i64")
              "Int64"
            elsif literal.ends_with?("_u8") || literal.ends_with?("u8")
              "UInt8"
            elsif literal.ends_with?("_u16") || literal.ends_with?("u16")
              "UInt16"
            elsif literal.ends_with?("_u32") || literal.ends_with?("u32")
              "UInt32"
            elsif literal.ends_with?("_u64") || literal.ends_with?("u64")
              "UInt64"
            elsif literal.ends_with?("_f32") || literal.ends_with?("f32")
              "Float32"
            elsif literal.ends_with?("_f64") || literal.ends_with?("f64")
              "Float64"
            else
              "Int32" # Default integer type
            end
          when Frontend::StringNode
            "String"
          when Frontend::SymbolNode
            "Symbol"
          when Frontend::BoolNode
            "Bool"
          when Frontend::NilNode
            "Nil"
          when Frontend::CharNode
            "Char"
          when Frontend::ArrayLiteralNode
            "Array"
          when Frontend::HashLiteralNode
            "Hash"
          when Frontend::TupleLiteralNode
            "Tuple"
          when Frontend::RangeNode
            "Range"
          when Frontend::RegexNode
            "Regex"
          when Frontend::IdentifierNode
            # Look up variable type from context
            name = Frontend.node_literal_string(node)
            if name && (macro_val = macro_variable_value(name, context))
              macro_val.type_name
            else
              nil
            end
          else
            nil
          end
        end

        # Get type name from a node (for sizeof/alignof)
        private def get_type_name_from_node(node) : String?
          case node
          when Frontend::IdentifierNode
            Frontend.node_literal_string(node)
          when Frontend::PathNode
            path_to_string(node)
          else
            nil
          end
        end

        # Return known sizes for primitive types (in bytes)
        private def primitive_type_size(type_name : String) : Int32?
          case type_name
          when "Int8", "UInt8", "Bool"
            1
          when "Int16", "UInt16"
            2
          when "Int32", "UInt32", "Float32", "Char"
            4
          when "Int64", "UInt64", "Float64"
            8
          when "Int128", "UInt128"
            16
          when "Pointer", "Reference", "String", "Array", "Hash", "Class"
            8 # Pointer size on 64-bit
          else
            nil
          end
        end

        # Return known alignments for primitive types
        private def primitive_type_alignment(type_name : String) : Int32?
          # For primitive types, alignment typically equals size (up to pointer size)
          size = primitive_type_size(type_name)
          return nil unless size
          {size, 8}.min # Max alignment is pointer size
        end

        private def emit_warning(message : String, location : ExprId? = nil)
          span = if location
                   @arena[location].span
                 else
                   Frontend::Span.new(0, 0, 1, 1, 1, 1)
                 end

          @diagnostics << Diagnostic.new(
            DiagnosticLevel::Warning,
            "W4001", # Macro warning codes
            message,
            span,
            primary_node_id: location
          )
        end

        private def intern_name(slice : Slice(UInt8)) : String
          # V2 safety: Slice is heap-allocated as pointer, can be null/corrupted.
          if sizeof(Slice(UInt8)) <= 8
            raw = slice.unsafe_as(UInt64)
            if raw == 0_u64 || raw < 4096_u64 || raw > 0x0000_7FFF_FFFF_FFFF_u64
              return ""
            end
          end
          ptr = slice.to_unsafe
          if ptr.address < 4096_u64 || slice.size <= 0 || slice.size > 1_000_000
            return ""
          end
          # V2 safety: @string_pool can be null due to V2 field access bugs.
          # Return plain String without interning if pool is unavailable.
          str = String.new(slice)
          pool = @string_pool
          pool_addr = pointerof(pool).as(Pointer(UInt64)).value
          if pool_addr == 0_u64 || pool_addr < 4096_u64
            return str
          end
          pool.intern_string(str)
        end
      end
    end
  end
end
