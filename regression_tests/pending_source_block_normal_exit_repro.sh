#!/usr/bin/env bash
# Exercise the source block callback path used by Indexable#[]? -> fetch.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
safe="$root/scripts/run_safe.sh"
stock="${ORIGINAL_CRYSTAL_BIN:-$(command -v crystal)}"
candidate="${1:-${ADAMAS_BIN:-$root/bin/adamas}}"
work="$(mktemp -d /tmp/adamas-source-block-normal-exit.XXXXXX)"
trap 'rm -rf -- "$work"' EXIT
export CRYSTAL_CACHE_DIR="$work/cache" RUN_SAFE_PASSTHROUGH_STDIO=1
link=()
if [[ "$(uname -s)" == Darwin ]]; then
  link=(--link-flags=-fuse-ld=/usr/bin/ld)
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
fi

fixture="$work/pending_source_block_normal_exit_repro.cr"
cat > "$fixture" <<'CRYSTAL'
lib Native
  fun putchar(value : Int32) : Int32
end

class Table
  def value : Int32
    5
  end
end

class VisitChildren
  def each(value : Int32)
    if value > 0
      yield value &- 1
    end
    self
  end
end

class LimitValues
  def self.fetch(index : Int32, default : Int32)
    fetch(index) { |original| default }
  end

  def self.fetch(index : Int32, &)
    check_index(index) { return yield index }
    yield index
  end

  def self.check_index(index : Int32)
    yield if index < 0
  end
end

class ExitLimit
  def self.threshold : Int32
    checked_limit
  end

  def self.checked_limit
    current_limit
  end

  def self.current_limit
    read_limit
  end

  def self.read_limit
    Native.putchar(65)
    LimitValues.fetch(-3, 1)
  end
end

class Collector
  @table = Table.new
  @children = VisitChildren.new
  @visits = 0

  def visits : Int32
    @visits
  end

  def cli(value : Int32) : Int32
    run_check(value)
  end

  private def run_check(value : Int32) : Int32
    root(value)
    @table.value
  end

  private def root(value : Int32) : Bool
    visit(value)
    true
  end

  private def visit(value : Int32)
    @visits &+= 1
    return if below_limit?(value)
    if value > 2
      visit(value &- 1)
    elsif value == 2
      handle_class(value)
    else
      @table
    end
  end

  private def handle_class(value : Int32)
    collect_class_body(value)
    @table
  end

  private def collect_class_body(value : Int32)
    @children.each(value) do |child|
      expand_accessor(child)
    end
  end

  private def expand_accessor(value : Int32)
    @children.each(value) do |child|
      visit(child)
    end
  end

  private def below_limit?(value : Int32) : Bool
    value < ExitLimit.threshold
  end
end

collector = Collector.new
Native.putchar(48 &+ collector.cli(3))
Native.putchar(48 &+ collector.visits)
Native.putchar(10)
CRYSTAL

printf 'AAA53\n' > "$work/expected"

for mode in original lazy eager; do
  case "$mode" in
    original) build=("$safe" "$stock" 60 2048 build --prelude=empty "${link[@]}") ;;
    lazy) build=(env ADAMAS_EAGER_MONO=0 "$safe" "$candidate" 60 2048 --no-prelude --no-ast-cache --no-llvm-cache) ;;
    eager) build=(env ADAMAS_EAGER_MONO=1 "$safe" "$candidate" 60 2048 --no-prelude --no-ast-cache --no-llvm-cache) ;;
  esac

  "${build[@]}" "$fixture" -o "$work/program" > "$work/$mode.build.log" 2>&1 || {
    cat "$work/$mode.build.log" >&2
    exit 1
  }
  "$safe" "$work/program" 5 512 > "$work/$mode.actual" 2> "$work/$mode.run.log" || {
    cat "$work/$mode.run.log" >&2
    exit 1
  }
  cmp "$work/expected" "$work/$mode.actual"
  if [[ "$mode" == original ]]; then
    cp "$work/original.actual" "$work/stock.actual"
  else
    cmp "$work/stock.actual" "$work/$mode.actual"
  fi
  echo "$mode matched stock output AAA53"
done
