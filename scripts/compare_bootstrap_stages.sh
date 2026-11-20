#!/usr/bin/env bash
# Emit, normalize, and compare HIR/MIR/LLVM IR across bootstrap stages.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/scripts/lib/bootstrap_evidence_contract.sh"
STAGE_DIR="${1:-/tmp/adamas_bootstrap_stages}"
CORPUS="${2:-$ROOT_DIR/regression_tests/bootstrap_semantic_corpus.cr}"
OUT_DIR="${3:-/tmp/adamas_bootstrap_ir}"
STAGE_COUNT="${BOOTSTRAP_COMPARE_STAGE_COUNT:-5}"

all_stages=(s1_bootstrap s2b s3b s4b s5b)
stages=()
kinds=(hir mir ll)
compilers=()
compiler_hashes=()

usage() {
  cat <<'USAGE'
Usage:
  scripts/compare_bootstrap_stages.sh [stage-dir] [corpus.cr] [out-dir]

Environment:
  BOOTSTRAP_COMPARE_STAGE_COUNT  compare the first N stages, 2..5 (default: 5)

Expected stage artifacts in stage-dir:
  s1_bootstrap, s2b, s3b, s4b, s5b

Fallback accepted:
  cv2_s1, cv2_s2, cv2_s3, cv2_s4, cv2_s5

A bootstrap_chain.manifest binds the comparison to the canonical cv2_sN
artifacts. Without a manifest, the stage directory is treated as manual input.
USAGE
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

if [[ ! "$STAGE_COUNT" =~ ^[2-5]$ ]]; then
  echo "error: BOOTSTRAP_COMPARE_STAGE_COUNT must be an integer from 2 through 5" >&2
  exit 2
fi
for ((idx = 0; idx < STAGE_COUNT; idx++)); do
  stages+=("${all_stages[$idx]}")
done

if [[ ! -d "$STAGE_DIR" ]]; then
  echo "error: stage dir not found: $STAGE_DIR" >&2
  exit 2
fi
if [[ ! -f "$CORPUS" ]]; then
  echo "error: corpus not found: $CORPUS" >&2
  exit 2
fi

stage_path() {
  local idx="$1"
  local name="${stages[$idx]}"
  local fallback="$STAGE_DIR/cv2_s$((idx + 1))"
  if [[ -x "$STAGE_DIR/$name" ]]; then
    printf '%s\n' "$STAGE_DIR/$name"
  elif [[ -x "$fallback" ]]; then
    printf '%s\n' "$fallback"
  else
    echo "error: missing executable for ${name} (or $fallback)" >&2
    return 1
  fi
}

input_error() {
  echo "error: $*" >&2
  exit 1
}

recorded_value() {
  bootstrap_manifest_value "$manifest" "$1"
}

input_hash() {
  local path="$1"
  [[ -f "$path" && ! -L "$path" && -s "$path" && "$(bootstrap_file_nlink "$path")" == 1 ]] || return 1
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 -- "$path" | awk '{print $1}'
  else
    sha256sum -- "$path" | awk '{print $1}'
  fi
}

check_compiler_hash() {
  local path="$1" expected="$2" actual
  [[ -x "$path" ]] && actual="$(input_hash "$path")" && [[ "$actual" == "$expected" ]] ||
    input_error "$(basename "$path") hash differs from its bootstrap chain receipt"
}

manifest="$STAGE_DIR/bootstrap_chain.manifest"
manifest_hash=""
if [[ -e "$manifest" || -L "$manifest" ]]; then
  manifest_hash="$(input_hash "$manifest")" &&
    bootstrap_manifest_has_unique_keys "$manifest" &&
    [[ "$(recorded_value manifest_schema)" == bootstrap_chain_v3 &&
       "$(recorded_value source_hash_consistent)" == 1 ]] ||
    input_error "invalid bootstrap chain manifest at $manifest"

  producer="$(recorded_value host_compiler_sha256)"
  [[ "$producer" =~ ^[0-9a-f]{64}$ ]] || input_error "invalid bootstrap chain host hash"
  for idx in "${!stages[@]}"; do
    number=$((idx + 1))
    key="stage$number"
    name="cv2_s$number"
    expected="$(recorded_value "${key}_output_sha256")"
    [[ "$(recorded_value "${key}_status")" == ok &&
       "$(recorded_value "${key}_output_rel")" == "$name" &&
       "$expected" =~ ^[0-9a-f]{64}$ &&
       "$(recorded_value "${key}_output_sha256_end")" == "$expected" ]] ||
      input_error "invalid bootstrap chain output receipt for $name"
    [[ "$(recorded_value "${key}_producer_sha256")" == "$producer" &&
       "$(recorded_value "${key}_producer_sha256_end")" == "$producer" ]] ||
      input_error "invalid bootstrap chain producer receipt for $name"
    if (( number > 1 )); then
      [[ "$(recorded_value "${key}_producer_matches_previous_output")" == yes ]] ||
        input_error "invalid bootstrap chain lineage for $name"
    fi
    compiler="$STAGE_DIR/$name"
    check_compiler_hash "$compiler" "$expected"
    compilers+=("$compiler")
    compiler_hashes+=("$expected")
    producer="$expected"
  done
  [[ "$(input_hash "$manifest")" == "$manifest_hash" ]] ||
    input_error "bootstrap chain manifest changed during preflight"
else
  for idx in "${!stages[@]}"; do
    compiler="$(stage_path "$idx")"
    compilers+=("$compiler")
  done
fi

mkdir -p "$OUT_DIR"

for idx in "${!stages[@]}"; do
  stage="${stages[$idx]}"
  compiler="${compilers[$idx]}"
  if [[ -n "$manifest_hash" ]]; then
    check_compiler_hash "$compiler" "${compiler_hashes[$idx]}"
  fi
  prefix="$OUT_DIR/$stage"
  "$ROOT_DIR/scripts/emit_bootstrap_ir.sh" "$compiler" "$CORPUS" "$prefix"
  for kind in "${kinds[@]}"; do
    "$ROOT_DIR/scripts/normalize_bootstrap_ir.sh" "$prefix.$kind" >"$prefix.$kind.norm"
  done
done

base="${stages[0]}"
for stage in "${stages[@]:1}"; do
  for kind in "${kinds[@]}"; do
    if ! diff -u "$OUT_DIR/$base.$kind.norm" "$OUT_DIR/$stage.$kind.norm" >"$OUT_DIR/$base-vs-$stage.$kind.diff"; then
      echo "SEMANTIC_DIFF: $base vs $stage ($kind)" >&2
      echo "diff: $OUT_DIR/$base-vs-$stage.$kind.diff" >&2
      exit 1
    fi
  done
done

if [[ -n "$manifest_hash" ]]; then
  [[ "$(input_hash "$manifest")" == "$manifest_hash" ]] ||
    input_error "bootstrap chain manifest changed during comparison"
  for idx in "${!stages[@]}"; do
    check_compiler_hash "${compilers[$idx]}" "${compiler_hashes[$idx]}"
  done
  echo "bootstrap input provenance=chain manifest_sha256=$manifest_hash"
else
  echo "bootstrap input provenance=manual"
fi

echo "SEMANTIC_EQ: ${stages[*]} ok corpus=$CORPUS out=$OUT_DIR"
