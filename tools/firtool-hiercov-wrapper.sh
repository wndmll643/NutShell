#!/usr/bin/env bash
# firtool wrapper that injects hier_cov CIRCT instrumentation between
# FIRRTL MLIR and Verilog emission stages.
#
# Mill (NutShell's build) calls this via --firtool-binary-path. For each
# firtool invocation:
#   1. Run firtool to dump FIRRTL MLIR (--ir-fir), suppressing Verilog
#   2. Run hiercov-opt to instrument the MLIR
#   3. Run firtool again on the instrumented MLIR with original args
#
# Skip mode: if HIERCOV_BYPASS=1, just exec firtool with the original args.
# Useful for sanity-checking that the wrapper isn't breaking the base build.
#
# Usage (transparent): just point FIRTOOL= at this wrapper. Mill's
# --firtool-binary-path will pick it up.

set -euo pipefail

FIRTOOL_REAL=${FIRTOOL_REAL:-/home/sinu/firtool-1.144/firtool-1.144.0/bin/firtool}
HIERCOV_OPT=${HIERCOV_OPT:-/home/sinu/hierarchical-fuzzing/hierfuzz/circt-hiercov/build/hiercov-opt}
HIERCOV_PASS=${HIERCOV_PASS:---hier-cov-ctrl-bucket-tree}

# Bypass: passthrough to firtool. Useful for testing the build env.
if [[ "${HIERCOV_BYPASS:-0}" == "1" ]]; then
  exec "$FIRTOOL_REAL" "$@"
fi

# Identify the input .fir file (last positional arg in mill's firtool call)
# and the output directory (--output-dir or fallback to PWD).
INPUT_FIR=""
OUTPUT_DIR=""
EXTRA_ARGS=()
SAW_DASH_O=0
for arg in "$@"; do
  case "$arg" in
    *.fir)         INPUT_FIR="$arg"; EXTRA_ARGS+=("$arg") ;;
    -o|--output-file) SAW_DASH_O=1; EXTRA_ARGS+=("$arg") ;;
    --split-verilog) EXTRA_ARGS+=("$arg") ;;
    --target-dir)  EXTRA_ARGS+=("$arg") ;;
    *)
      if [[ "$SAW_DASH_O" == "1" ]]; then
        # value after -o/--output-file
        SAW_DASH_O=0
        EXTRA_ARGS+=("$arg")
      else
        EXTRA_ARGS+=("$arg")
      fi
      ;;
  esac
done

if [[ -z "$INPUT_FIR" ]]; then
  # No .fir input — probably a help or version call. Just passthrough.
  exec "$FIRTOOL_REAL" "$@"
fi

# Create a temp dir for the intermediate MLIR
WORK=$(mktemp -d -t hiercov-wrapper.XXXXXX)
trap "rm -rf '$WORK'" EXIT

INTERMEDIATE_MLIR="$WORK/stage1.mlir"
INSTRUMENTED_MLIR="$WORK/stage2.mlir"

# Stage 1: parse .fir → MLIR (no Verilog emission yet)
"$FIRTOOL_REAL" "$INPUT_FIR" \
  --ir-fir --disable-opt \
  -o "$INTERMEDIATE_MLIR"

# Stage 2: apply hier_cov instrumentation
"$HIERCOV_OPT" "$HIERCOV_PASS" "$INTERMEDIATE_MLIR" -o "$INSTRUMENTED_MLIR"

# Stage 3: re-run firtool from the instrumented MLIR through to Verilog.
# We replace the .fir argument with the instrumented .mlir and let firtool
# do its normal output handling (--output-file, --split-verilog, etc.).
REPLACED_ARGS=()
for arg in "${EXTRA_ARGS[@]}"; do
  if [[ "$arg" == "$INPUT_FIR" ]]; then
    REPLACED_ARGS+=("$INSTRUMENTED_MLIR")
  else
    REPLACED_ARGS+=("$arg")
  fi
done

exec "$FIRTOOL_REAL" "${REPLACED_ARGS[@]}"
