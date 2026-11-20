#!/usr/bin/env bash
# Preserve an admitted reference subtype in the selected method body while
# retaining strict checks for invalid subclasses and unrelated arguments.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
safe="$root/scripts/run_safe.sh"
compiler="${1:-$root/bin/adamas}"
oracle="${CRYSTAL_BIN:-}"
work="$(mktemp -d "${TMPDIR:-/tmp}/abstract-reference-actual.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

cat > "$work/base.cr" <<'CRYSTAL'
abstract class LoopBase
end

abstract class Poller < LoopBase
end

class Concrete < Poller
end

class Other < LoopBase
end

class Unrelated
end

class Descriptor
  @owner : Poller?

  def install(owner : LoopBase) : Nil
    @owner = owner
    nil
  end
end

Descriptor.new.install(Concrete.new)
CRYSTAL

sed 's/Descriptor.new.install(Concrete.new)/Descriptor.new.install(Other.new)/' \
  "$work/base.cr" > "$work/other.cr"
sed 's/Descriptor.new.install(Concrete.new)/Descriptor.new.install(Unrelated.new)/' \
  "$work/base.cr" > "$work/unrelated.cr"

if [[ -n "$oracle" ]]; then
  "$safe" "$oracle" 30 2048 build --no-codegen "$work/base.cr"
  if "$safe" "$oracle" 30 2048 build --no-codegen "$work/other.cr" > "$work/oracle-other.log" 2>&1 ||
     ! grep -Fq "not Other" "$work/oracle-other.log"; then
    cat "$work/oracle-other.log" >&2
    echo "ERROR: Crystal did not reject Other at the ivar assignment" >&2
    exit 1
  fi
  if "$safe" "$oracle" 30 2048 build --no-codegen "$work/unrelated.cr" > "$work/oracle-unrelated.log" 2>&1 ||
     ! grep -Fq "to 'Descriptor#install' to be LoopBase, not Unrelated" "$work/oracle-unrelated.log"; then
    cat "$work/oracle-unrelated.log" >&2
    echo "ERROR: Crystal did not reject Unrelated at overload selection" >&2
    exit 1
  fi
fi

if ! "$safe" "$compiler" 30 2048 --no-prelude --no-ast-cache --no-llvm-cache \
  "$work/base.cr" -o "$work/valid" > "$work/valid.log" 2>&1; then
  cat "$work/valid.log" >&2
  exit 1
fi
"$safe" "$work/valid" 5 256

if "$safe" "$compiler" 30 2048 --no-prelude --no-ast-cache --no-llvm-cache \
  "$work/other.cr" -o "$work/other" > "$work/other.log" 2>&1; then
  echo "ERROR: Other unexpectedly passed the Poller? assignment" >&2
  exit 1
fi
if ! grep -Fq "instance variable '@owner' of Descriptor must be Nil | Poller, not Other" "$work/other.log"; then
  cat "$work/other.log" >&2
  echo "ERROR: Other did not fail at the strict ivar assignment" >&2
  exit 1
fi

if "$safe" "$compiler" 30 2048 --no-prelude --no-ast-cache --no-llvm-cache \
  "$work/unrelated.cr" -o "$work/unrelated" > "$work/unrelated.log" 2>&1; then
  echo "ERROR: Unrelated unexpectedly passed the LoopBase argument restriction" >&2
  exit 1
fi
if ! grep -Fq "no overload matches Descriptor#install" "$work/unrelated.log"; then
  cat "$work/unrelated.log" >&2
  echo "ERROR: Unrelated did not fail at call-site overload selection" >&2
  exit 1
fi

echo "PASS: Concrete uses a concrete body; Other and Unrelated remain rejected"
