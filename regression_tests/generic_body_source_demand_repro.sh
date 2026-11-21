#!/usr/bin/env bash
# Verify that generic layout materialization does not check an unused body.
# Usage: generic_body_source_demand_repro.sh <adamas> <crystal>
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 <adamas> <crystal>" >&2
  exit 2
fi

safe="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/adamas-generic-demand.XXXXXX")"
trap 'rm -rf "$work"' EXIT

cat > "$work/common.cr" <<'CRYSTAL'
lib LibC
  fun exit(code : Int32) : NoReturn
end

class ReferencePayload
  @value : Int64 = 0_i64
end

class GenericProbe(T)
  def self.good
    7
  end

  def self.requires_reference
    instance_sizeof(T)
  end

  def instance_requires_reference
    instance_sizeof(T)
  end
end
CRYSTAL

cp "$work/common.cr" "$work/selected.cr"
cat >> "$work/selected.cr" <<'CRYSTAL'
LibC.exit(1) unless GenericProbe(Int32).good == 7
LibC.exit(2) unless GenericProbe(ReferencePayload).requires_reference == instance_sizeof(ReferencePayload)
LibC.exit(3) unless GenericProbe(ReferencePayload).new.instance_requires_reference == instance_sizeof(ReferencePayload)
LibC.exit(0)
CRYSTAL

for compiler in crystal adamas; do
  if [[ "$compiler" == crystal ]]; then
    compile=("$safe" "$2" 35 4096 build --prelude=empty)
  else
    compile=("$safe" "$1" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache)
  fi
  "${compile[@]}" "$work/selected.cr" -o "$work/selected" > "$work/selected.log" 2>&1 ||
    { cat "$work/selected.log" >&2; exit 1; }
  "$safe" "$work/selected" 10 512

  for invalid_call in 'GenericProbe(Int32).requires_reference' 'GenericProbe(Int32).new.instance_requires_reference'; do
    cp "$work/common.cr" "$work/rejected.cr"
    printf '%s\n' "LibC.exit($invalid_call)" >> "$work/rejected.cr"
    if "${compile[@]}" "$work/rejected.cr" -o "$work/rejected" > "$work/rejected.log" 2>&1 ||
       ! grep -Fq 'instance_sizeof can only be used with a class' "$work/rejected.log"; then
      cat "$work/rejected.log" >&2
      exit 1
    fi
  done
done

echo "PASS: generic bodies are checked for selected class and instance calls"
