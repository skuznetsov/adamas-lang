require "spec"
require "file_utils"
require "digest/sha256"

describe "bootstrap stage comparison scripts" do
  it "admits the early s1_bootstrap-to-s2b semantic gate" do
    root = File.expand_path("..", __DIR__)
    script_path = File.join(root, "scripts", "compare_bootstrap_stages.sh")
    script = File.read(script_path)

    script.should contain(%(BOOTSTRAP_COMPARE_STAGE_COUNT:-5))
    script.should contain(%(compare the first N stages, 2..5))

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = Process.run(
      script_path,
      output: stdout,
      error: stderr,
      env: {"BOOTSTRAP_COMPARE_STAGE_COUNT" => "1"}
    )

    status.exit_code.should eq(2)
    "#{stdout}#{stderr}".should contain("must be an integer from 2 through 5")
  end

  it "checks every selected chain artifact before invoking a compiler" do
    root = File.expand_path("..", __DIR__)
    comparator = File.join(root, "scripts", "compare_bootstrap_stages.sh")
    work = File.tempname("adamas_compare_provenance_", nil)
    Dir.mkdir(work)
    begin
      corpus = File.join(work, "source.cr")
      ir_dir = File.join(work, "ir")
      manifest = File.join(work, "bootstrap_chain.manifest")
      File.write(corpus, "1\n")
      paths = (1..2).map do |stage|
        path = File.join(work, "cv2_s#{stage}")
        script = <<-'SH'
          #!/bin/sh
          set -eu
          printf '%s\n' "${0##*/}" >> "$1.invoked"
          kind=$5
          [ "$kind" != llvm-ir ] || kind=ll
          printf '%s\n' "$kind" > "$7.$kind"
          SH
        File.write(path, script + "\n# stage #{stage}\n")
        File.chmod(path, 0o755)
        path
      end
      invocations = "#{corpus}.invoked"
      hashes = paths.map { |path| Digest::SHA256.hexdigest(File.read(path)) }
      host = "f" * 64
      receipt = String.build do |io|
        io.puts "manifest_schema=bootstrap_chain_v3"
        io.puts "status=failed"
        io.puts "source_hash_consistent=1"
        io.puts "requested_stages=3"
        io.puts "recorded_stages=3"
        io.puts "stage3_status=failed"
        io.puts "host_compiler_sha256=#{host}"
        hashes.each_with_index do |hash, idx|
          stage = idx + 1
          producer = idx == 0 ? host : hashes[idx - 1]
          io.puts "stage#{stage}_status=ok"
          io.puts "stage#{stage}_output_rel=cv2_s#{stage}"
          io.puts "stage#{stage}_output_sha256=#{hash}"
          io.puts "stage#{stage}_output_sha256_end=#{hash}"
          io.puts "stage#{stage}_producer_sha256=#{producer}"
          io.puts "stage#{stage}_producer_sha256_end=#{producer}"
          io.puts "stage#{stage}_producer_matches_previous_output=#{idx == 0 ? "not_applicable" : "yes"}"
        end
      end
      File.write(manifest, receipt)
      run = ->(stdout : IO, stderr : IO) do
        Process.run(comparator, [work, corpus, ir_dir], output: stdout, error: stderr,
          env: {"BOOTSTRAP_COMPARE_STAGE_COUNT" => "2"})
      end

      # Keep the valid stage-one compiler and receipt. Replacing only stage two
      # must fail before even the stage-one compiler runs.
      original = File.read(paths[1])
      File.write(paths[1], original + "# replacement\n")
      errors = IO::Memory.new
      run.call(IO::Memory.new, errors).success?.should be_false
      errors.to_s.should contain("cv2_s2 hash")
      File.exists?(invocations).should be_false
      File.exists?(ir_dir).should be_false

      File.write(paths[1], original)
      File.write(manifest, receipt + "stage2_output_rel=cv2_s2\n")
      errors = IO::Memory.new
      run.call(IO::Memory.new, errors).success?.should be_false
      errors.to_s.should contain("invalid bootstrap chain manifest")
      File.exists?(invocations).should be_false

      File.write(manifest, receipt.sub("stage2_producer_sha256=#{hashes[0]}", "stage2_producer_sha256=#{host}"))
      errors = IO::Memory.new
      run.call(IO::Memory.new, errors).success?.should be_false
      errors.to_s.should contain("invalid bootstrap chain producer receipt for cv2_s2")
      File.exists?(invocations).should be_false
      File.write(manifest, receipt)

      # The stable alias may now refer to an unrelated compiler. A chain
      # comparison must execute the receipt-bound canonical binary.
      File.symlink(paths[0], File.join(work, "s2b"))
      stdout = IO::Memory.new
      status = run.call(stdout, IO::Memory.new)
      status.success?.should be_true
      stdout.to_s.should contain("SEMANTIC_EQ: s1_bootstrap s2b")
      File.read_lines(invocations).should eq(%w[cv2_s1 cv2_s1 cv2_s1 cv2_s2 cv2_s2 cv2_s2])

      File.delete(manifest)
      File.delete(invocations)
      stdout = IO::Memory.new
      run.call(stdout, IO::Memory.new).success?.should be_true
      stdout.to_s.should contain("bootstrap input provenance=manual")
      File.read_lines(invocations).should eq(%w[cv2_s1 cv2_s1 cv2_s1 s2b s2b s2b])
    ensure
      FileUtils.rm_rf(work)
    end
  end

  it "preserves SSA def-use differences during normalization" do
    root = File.expand_path("..", __DIR__)
    normalizer = File.join(root, "scripts", "normalize_bootstrap_ir.sh")
    workdir = File.join(Dir.tempdir, "adamas_normalize_ssa_#{Process.pid}_#{Random.rand(1_000_000)}")
    Dir.mkdir(workdir)
    left = File.join(workdir, "left.mir")
    right = File.join(workdir, "right.mir")

    begin
      File.write(left, "%1 = literal 1\n%2 = literal 2\nreturn %1\n")
      File.write(right, "%1 = literal 1\n%2 = literal 2\nreturn %2\n")

      normalized = [left, right].map do |path|
        output = IO::Memory.new
        status = Process.run(normalizer, [path], output: output)
        status.success?.should be_true
        output.to_s
      end

      normalized[0].should_not eq(normalized[1])
      normalized[0].should contain("return %1")
      normalized[1].should contain("return %2")
    ensure
      File.delete(left) if File.exists?(left)
      File.delete(right) if File.exists?(right)
      Dir.delete(workdir) if Dir.exists?(workdir)
    end
  end

  it "preserves generated callback identity and numeric constants" do
    root = File.expand_path("..", __DIR__)
    normalizer = File.join(root, "scripts", "normalize_bootstrap_ir.sh")
    input = IO::Memory.new("call @__crystal_block_proc_51\ncall @__crystal_block_proc_52\nvalue=0x10\n")
    output = IO::Memory.new

    status = Process.run(normalizer, input: input, output: output)

    status.success?.should be_true
    normalized = output.to_s
    normalized.should contain("__crystal_block_proc_51")
    normalized.should contain("__crystal_block_proc_52")
    normalized.should contain("0x10")
  end

  it "rejects stale IR artifacts when a compiler reports success without emitting" do
    root = File.expand_path("..", __DIR__)
    emitter = File.join(root, "scripts", "emit_bootstrap_ir.sh")
    workdir = File.join(Dir.tempdir, "adamas_stale_bootstrap_ir_#{Process.pid}_#{Random.rand(1_000_000)}")
    compiler = File.join(workdir, "success-without-output")
    source = File.join(workdir, "probe.cr")
    prefix = File.join(workdir, "stage")
    FileUtils.mkdir_p(workdir)

    begin
      File.write(compiler, "#!/bin/sh\nexit 0\n")
      File.chmod(compiler, 0o755)
      File.write(source, "1\n")

      %w[hir mir ll].each do |step|
        File.write("#{prefix}.#{step}.out.#{step}", "stale internal #{step}\n")
        File.write("#{prefix}.#{step}", "stale public #{step}\n")
      end

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(emitter, [compiler, source, prefix], output: stdout, error: stderr)

      status.success?.should be_false
      "#{stdout}#{stderr}".should contain("expected hir artifact missing")
      %w[hir mir ll].each do |kind|
        File.exists?("#{prefix}.#{kind}").should be_false
      end
    ensure
      FileUtils.rm_rf(workdir)
    end
  end

  it "publishes three fresh artifacts and passes the requested flags exactly once" do
    emitter = File.expand_path("../scripts/emit_bootstrap_ir.sh", __DIR__)
    work = File.join(Dir.tempdir, "adamas_emit_fresh_#{Process.pid}_#{Random.rand(1_000_000)}")
    Dir.mkdir(work)
    begin
      compiler = File.join(work, "compiler")
      source = File.join(work, "source.cr")
      prefix = File.join(work, "stage")
      File.write(source, "1\n")
      File.write(compiler, <<-'SH')
        #!/bin/sh
        set -eu
        [ "$#" -eq 8 ]
        [ "$2" = "--no-prelude" ]
        [ "$3" = "--no-link" ]
        [ "$4" = "--emit" ]
        [ "$6" = "-o" ]
        [ "$8" = "--no-ast-cache" ]
        case "$5" in
          hir|mir) kind=$5 ;;
          llvm-ir) kind=ll ;;
          *) exit 1 ;;
        esac
        if [ -f "$1.partial" ] && [ "$kind" = "mir" ]; then exit 0; fi
        printf "%s\n" "$kind" > "$7.$kind"
        SH
      File.chmod(compiler, 0o755)
      stderr = IO::Memory.new
      Process.run(emitter, [compiler, source, prefix, "--no-ast-cache"], error: stderr).success?.should be_true
      %w[hir mir ll].each { |kind| File.read("#{prefix}.#{kind}").should eq("#{kind}\n") }

      Dir.mkdir("#{prefix}.emit.lock")
      Process.run(emitter, [compiler, source, prefix, "--no-ast-cache"], error: stderr).success?.should be_false
      %w[hir mir ll].each { |kind| File.read("#{prefix}.#{kind}").should eq("#{kind}\n") }
      Dir.delete("#{prefix}.emit.lock")

      File.write("#{source}.partial", "")
      Process.run(emitter, [compiler, source, prefix, "--no-ast-cache"], error: stderr).success?.should be_false
      stderr.to_s.should contain("expected mir artifact missing")
      %w[hir mir ll].each { |kind| File.exists?("#{prefix}.#{kind}").should be_false }
    ensure
      FileUtils.rm_rf(work)
    end
  end
end
