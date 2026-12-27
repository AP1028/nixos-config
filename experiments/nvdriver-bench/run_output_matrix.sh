#!/usr/bin/env bash
# Run deterministic output checks over TP/PP and DFlash-on/off layouts.
# Usage: run_output_matrix.sh <mode-label> [layout ...]
set -uo pipefail

MODE_LABEL="${1:-mode}"
shift || true
OUT="/home/tianyixia/models/bench-results/outputs-${MODE_LABEL}"
BENCH_DIR="/home/tianyixia/nvdriver-bench"
IMAGE="ghcr.io/weicj/vllm-2080ti-definitive:v0.3.7-post3"
MODEL_DIR="/home/tianyixia/models/Qwen4-35B-A3B-NVFP4"
HELPER="$BENCH_DIR/output_check.py"
BASE_PROFILE="2x2080Ti/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-4x262K-text-image.env"
NO_SPEC="SPECULATIVE_METHOD=none SPECULATIVE_TOKENS=0 DECODE_CONTEXT_PARALLEL_SIZE="
PORT=9001

mkdir -p "$OUT"
log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$OUT/runner.log"; }
log "mode=$MODE_LABEL out=$OUT"

sudo -n systemctl stop model-control >/dev/null 2>&1 || true
stop-strata-qwen38 >/dev/null 2>&1 || true
stop-vllm-qwen4 >/dev/null 2>&1 || true

run_layout() {
  local label=$1 tp=$2 pp=$3 profile=$4 extra=$5 gpus=$6 max_seqs=${7:-4}
  local out_json="$OUT/$label.json"
  local startlog="$OUT/$label-start.log"
  if [[ "${SKIP_EXISTING:-0}" == 1 && -s "$out_json" ]]; then
    log "skipping $label (existing)"
    return 0
  fi
  stop-vllm-qwen4 >/dev/null 2>&1 || true
  sleep 1
  env_args=(
    "GPU_DEVICES=$gpus" "TP_SIZE=$tp" "PP_SIZE=$pp" "PROFILE=$profile"
    "MAX_MODEL_LEN=262144" "MAX_NUM_SEQS=$max_seqs"
    "SERVED_NAME=output-$MODE_LABEL-$label" "PORT=$PORT" "START_TIMEOUT=1800"
  )
  if [[ -n "$extra" ]]; then
    # shellcheck disable=SC2206
    env_args+=($extra)
  fi
  log "starting $label (TP$tp PP$pp profile=$profile extra=$extra gpus=$gpus)"
  if ! timeout 1900 env "${env_args[@]}" run-vllm-qwen4 > "$startlog" 2>&1; then
    log "  start FAILED rc=$? (see $startlog)"
    tail -n 8 "$startlog" >> "$OUT/runner.log" || true
    stop-vllm-qwen4 >/dev/null 2>&1 || true
    return 0
  fi
  local container
  container=$(docker ps --format '{{.Names}}' | grep -v strata | head -1)
  if [[ -n "$container" ]]; then
    docker logs "$container" > "$OUT/$label-container.log" 2>&1 || true
  fi
  if ! curl -fsS --max-time 10 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
    log "  health check failed"
    stop-vllm-qwen4 >/dev/null 2>&1 || true
    return 0
  fi
  if docker run --rm --network host \
      --user "$(id -u):$(id -g)" --workdir /tmp \
      --env HOME=/tmp --env HF_HOME=/tmp/hf \
      --env HF_HUB_OFFLINE=1 --env TRANSFORMERS_OFFLINE=1 \
      --mount "type=bind,source=$HELPER,target=/tmp/output_check.py,readonly" \
      --mount "type=bind,source=$MODEL_DIR,target=$MODEL_DIR,readonly" \
      --mount "type=bind,source=$OUT,target=/out" \
      --entrypoint python3 "$IMAGE" /tmp/output_check.py \
      --model-dir "$MODEL_DIR" --served-name "output-$MODE_LABEL-$label" \
      --base-url "http://127.0.0.1:$PORT/v1" \
      --out "/out/$label.json" > "$OUT/$label-check.log" 2>> "$OUT/$label-check.err"; then
    log "  output check OK: $(tr '\n' ' ' < "$OUT/$label-check.log")"
  else
    log "  output check FAILED (see $OUT/$label-check.err)"
  fi
  stop-vllm-qwen4 >/dev/null 2>&1 || true
}

# label tp pp profile extra gpus
if [[ $# -gt 0 ]]; then
  layouts=("$@")
else
  layouts=(tp2pp1-dflash tp2pp1-nospec tp4pp1-dcp2-dflash tp4pp1-nospec tp2pp2-dflash tp2pp2-nospec pp4-dflash pp4-nospec)
fi
for layout in "${layouts[@]}"; do
  case "$layout" in
    tp2pp1-dflash) run_layout tp2pp1-dflash 2 1 "$BASE_PROFILE" "" "0,1" 2 ;;
    tp2pp1-nospec) run_layout tp2pp1-nospec 2 1 "$BASE_PROFILE" "$NO_SPEC" "0,1" 2 ;;
    tp4pp1-dcp2-dflash) run_layout tp4pp1-dcp2-dflash 4 1 "4xT10/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-4x262K-text-image.env" "" "0,1,2,3" ;;
    tp4pp1-nospec) run_layout tp4pp1-nospec 4 1 "$BASE_PROFILE" "$NO_SPEC" "0,1,2,3" ;;
    tp2pp2-dflash) run_layout tp2pp2-dflash 2 2 "$BASE_PROFILE" "" "0,1,2,3" ;;
    tp2pp2-nospec) run_layout tp2pp2-nospec 2 2 "$BASE_PROFILE" "$NO_SPEC" "0,1,2,3" ;;
    pp4-dflash) run_layout pp4-dflash 1 4 "$BASE_PROFILE" "" "0,1,2,3" ;;
    pp4-nospec) run_layout pp4-nospec 1 4 "$BASE_PROFILE" "$NO_SPEC" "0,1,2,3" ;;
    *) log "unknown layout $layout" ;;
  esac
done
log "done"
