#!/usr/bin/env bash
# Reproducible benchmark suite for a driver/unlock mode on nixos-gpu-host.
# Usage: run_suite.sh <mode-label> [output-dir]
set -uo pipefail

MODE_LABEL=${1:?usage: run_suite.sh <mode-label> [output-dir]}
OUT=${2:-/home/tianyixia/models/bench-results/$MODE_LABEL}
BENCH_DIR=${BENCH_DIR:-/home/tianyixia/nvdriver-bench}
IMAGE=${VLLM_IMAGE:-ghcr.io/weicj/vllm-2080ti-definitive:v0.3.7-post3}
MODEL_DIR=${MODEL_DIR:-/home/tianyixia/models/Qwen4-35B-A3B-NVFP4}
SERVED_NAME=${SERVED_NAME:-qwen4-bench}
PORT=${PORT:-9001}
KEY_FILE=${KEY_FILE:-/home/tianyixia/models/strata-api-key}
mkdir -p "$OUT"

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*" | tee -a "$OUT/runner.log"; }

find_vllm_source() {
  local p
  while IFS= read -r p; do
    if [[ -f "$p/tools/profile_request.py" && -f "$p/launcher.sh" && -d "$p/profiles/4xT10/qwen4-35b-a3b" ]]; then
      printf '%s\n' "$p"
      return 0
    fi
  done < <(ls -dt /nix/store/*-source 2>/dev/null)
  return 1
}
VLLM_SRC=${VLLM_SRC:-$(find_vllm_source)}
HELPER="$VLLM_SRC/tools/profile_request.py"
log "mode=$MODE_LABEL out=$OUT vllm_src=$VLLM_SRC"

# ---------- system snapshot ----------
log "capturing system info"
{
  date -Is
  hostname
  uname -a
  printf 'cmdline: '; cat /proc/cmdline
  printf '\n/proc/driver/nvidia/version:\n'; cat /proc/driver/nvidia/version 2>&1 || true
  printf '\nnvidia-smi -L:\n'; nvidia-smi -L
  printf '\nnvidia-smi:\n'; nvidia-smi
  printf '\nnvidia-smi query:\n'
  nvidia-smi --query-gpu=index,name,driver_version,pci.bus_id,memory.total,uuid,compute_mode --format=csv
  printf '\nnvidia-smi topo -m:\n'; nvidia-smi topo -m
  printf '\nnvidia-smi topo -p2p r:\n'; nvidia-smi topo -p2p r
  printf '\nnvidia-smi topo -p2p w:\n'; nvidia-smi topo -p2p w
  printf '\nmodules:\n'; lsmod | grep -E 'nvidia|gpu_unlock|nvidia_rs' || true
  printf '\njournal boot (filtered):\n'
  journalctl -k -b --no-pager 2>/dev/null | grep -iE 'gpu_unlock|nvidia_rs|NVRM|nvidia-drm|GSP|nvidia.*firmware|nvidia.*probe' | tail -n 250 || true
  printf '\nrepo HEAD:\n'; git -C /home/tianyixia/nixos-config log -1 --oneline 2>&1 || true
  printf '\ndocker images:\n'; docker images --format '{{.Repository}}:{{.Tag}} {{.ID}}' | head -n 30 || true
  printf '\ncontainer state:\n'; docker ps -a --format '{{.Names}} {{.Image}} {{.Status}}' || true
} > "$OUT/system.txt" 2>&1

# ---------- stop managed services/containers ----------
log "stopping model-control and inference containers"
sudo -n systemctl stop model-control >/dev/null 2>&1 || true
stop-strata-qwen38 >/dev/null 2>&1 || true
stop-vllm-qwen4 >/dev/null 2>&1 || true
docker ps -a --format '{{.Names}}' | while read -r c; do
  [[ -n "$c" ]] && docker rm -f "$c" >/dev/null 2>&1 || true
done
sleep 2

GPU_ARGS=()
while IFS= read -r uuid; do
  [[ -n "$uuid" ]] && GPU_ARGS+=(--device "nvidia.com/gpu=$uuid")
done < <(nvidia-smi --query-gpu=uuid --format=csv,noheader)
log "GPU CDI args count=${#GPU_ARGS[@]}"

GPU_CONTAINER=(
  docker run --rm --network host --shm-size 2g "${GPU_ARGS[@]}"
  --user "$(id -u):$(id -g)" --workdir /tmp
  --env HOME=/tmp --env HF_HOME=/tmp/hf
  --env HF_HUB_OFFLINE=1 --env TRANSFORMERS_OFFLINE=1
  --mount "type=bind,source=$BENCH_DIR,target=/bench,readonly"
  --mount "type=bind,source=$OUT,target=/out"
  --entrypoint python3 "$IMAGE"
)

run_gpu_container() {
  docker run --rm --network host --shm-size 2g "${GPU_ARGS[@]}" \
    --user "$(id -u):$(id -g)" --workdir /tmp \
    --env HOME=/tmp --env HF_HOME=/tmp/hf \
    --env HF_HUB_OFFLINE=1 --env TRANSFORMERS_OFFLINE=1 \
    --mount "type=bind,source=$BENCH_DIR,target=/bench,readonly" \
    --mount "type=bind,source=$OUT,target=/out" \
    --entrypoint python3 "$IMAGE" "$@"
}

# ---------- GPU peer/GEMM microbench ----------
if [[ "${RUN_GPU_BENCH:-1}" == 1 ]]; then
  log "running GPU microbenchmark"
  timeout 300 "${GPU_CONTAINER[@]}" /bench/gpu_bench.py --out /out/gpu_bench.json \
    > "$OUT/gpu_bench.log" 2>&1 && log "gpu_bench ok" || log "gpu_bench FAILED (see gpu_bench.log)"
else
  log "skipping GPU microbenchmark"
fi

# ---------- NCCL bandwidth ----------
if [[ "${RUN_NCCL:-1}" == 1 ]]; then
  log "running NCCL all-reduce benchmark"
  timeout 420 "${GPU_CONTAINER[@]}" /bench/nccl_bench.py \
    --configs "0,1;2,3;0,2;0,3;1,2;0,1,2,3" \
    --out /out/nccl_bench.json > "$OUT/nccl_bench.log" 2>&1 \
    && log "nccl_bench ok" || log "nccl_bench FAILED (see nccl_bench.log)"
else
  log "skipping NCCL benchmark"
fi

# ---------- helper for vLLM samples ----------
run_helper() {
  local prompt=$1 gen=$2 label=$3 variant=$4 concur=${5:-1}
  local args=(
    --model-dir "$MODEL_DIR" --served-name "$SERVED_NAME"
    --base-url "http://127.0.0.1:$PORT/v1" --endpoint completions
    --prompt-tokens "$prompt" --gen-tokens "$gen"
    --label "$label" --prompt-variant "$variant" --out /dev/null
    --ignore-eos --repeat-text " 1 2 3 4" --read-timeout 300
  )
  if (( concur > 1 )); then
    args+=(--concurrency "$concur")
  fi
  docker run --rm --network host \
    --user "$(id -u):$(id -g)" --workdir /tmp \
    --env HOME=/tmp --env HF_HOME=/tmp/hf \
    --env HF_HUB_OFFLINE=1 --env TRANSFORMERS_OFFLINE=1 \
    --mount "type=bind,source=$HELPER,target=/tmp/profile_request.py,readonly" \
    --mount "type=bind,source=$MODEL_DIR,target=$MODEL_DIR,readonly" \
    --entrypoint python3 "$IMAGE" /tmp/profile_request.py "${args[@]}"
}

stop_vllm() {
  stop-vllm-qwen4 >/dev/null 2>&1 || true
  sleep 2
}

run_vllm_layout() {
  local label=$1 tp=$2 pp=$3 profile=$4 extra=$5
  local json="$OUT/vllm-$label.jsonl"
  local startlog="$OUT/vllm-$label-start.log"
  if [[ -n "${VLLM_LAYOUTS:-}" && ",${VLLM_LAYOUTS}," != *",${label},"* ]]; then
    log "skipping vLLM layout $label (not selected)"
    return 0
  fi
  if [[ "${SKIP_EXISTING:-0}" == 1 && -s "$json" ]]; then
    log "skipping vLLM layout $label (existing $json)"
    return 0
  fi
  : > "$json"
  stop_vllm
  log "starting vLLM layout $label (TP$tp PP$pp profile=$profile)"
  local env_args=(
    "PROFILE=$profile"
    "GPU_DEVICES=0,1,2,3"
    "TP_SIZE=$tp"
    "PP_SIZE=$pp"
    "MAX_MODEL_LEN=262144"
    "MAX_NUM_SEQS=4"
    "SERVED_NAME=$SERVED_NAME"
    "PORT=$PORT"
    "START_TIMEOUT=1800"
  )
  if [[ -n "$extra" ]]; then
    # shellcheck disable=SC2206
    env_args+=($extra)
  fi
  if timeout 1900 env "${env_args[@]}" run-vllm-qwen4 > "$startlog" 2>&1; then
    log "  $label healthy; container=$(docker ps --format '{{.Names}}' | grep -v strata | head -1)"
  else
    log "  $label START FAILED rc=$? (see $startlog)"
    docker ps -a --format '{{.Names}} {{.Status}}' >> "$startlog" 2>&1 || true
    for c in $(docker ps -a --format '{{.Names}}' | grep -v strata); do
      docker logs "$c" > "$OUT/vllm-$label-container.log" 2>&1 || true
    done
    stop_vllm
    return 0
  fi

  local container
  container=$(docker ps --format '{{.Names}}' | grep -v strata | head -1)
  if [[ -n "$container" ]]; then
    docker logs "$container" > "$OUT/vllm-$label-container.log" 2>&1 || true
    docker logs "$container" 2>&1 | grep -E 'GPU KV cache size|Maximum concurrency|Parallel|pipeline|Loading model|Model loading|took|error|ERROR|NotImplemented|Traceback' | tail -n 80 > "$OUT/vllm-$label-keylog.txt" || true
    docker exec "$container" nvidia-smi --query-gpu=index,memory.used,memory.total --format=csv,noheader > "$OUT/vllm-$label-gpumem.txt" 2>&1 || true
  fi
  if ! curl -fsS --max-time 10 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
    log "  $label health check failed"
    stop_vllm
    return 0
  fi

  log "  $label warmup 4K/128"
  run_helper 4096 128 "warmup-$label" "warmup-$MODE_LABEL-$label" >/dev/null 2>&1 || true
  local i
  for i in 1 2 3; do
    log "  $label 4K/128 sample $i"
    if ! run_helper 4096 128 "4K-128-$i" "bench-$MODE_LABEL-$label-$i" >> "$json" 2>> "$OUT/vllm-$label-errors.log"; then
      log "  $label sample $i failed"
    fi
  done
  log "  $label 32K/512"
  run_helper 32768 512 "32K-512" "bench-$MODE_LABEL-$label-32k" >> "$json" 2>> "$OUT/vllm-$label-errors.log" || log "  $label 32K/512 failed"
  docker logs "$container" 2>&1 | grep -E 'GPU KV cache size|Maximum concurrency' | tail -n 4 >> "$OUT/vllm-$label-keylog.txt" 2>/dev/null || true
  stop_vllm
  log "  $label done; records=$(wc -l < "$json")"
}

# ---------- vLLM layouts ----------
if [[ "${RUN_VLLM:-1}" == 1 ]]; then
  BASE_PROFILE="2x2080Ti/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-4x262K-text-image.env"
  run_vllm_layout "tp4pp1-nospec" 4 1 "$BASE_PROFILE" "SPECULATIVE_METHOD=none SPECULATIVE_TOKENS=0 DECODE_CONTEXT_PARALLEL_SIZE="
  run_vllm_layout "tp2pp2-nospec" 2 2 "$BASE_PROFILE" "SPECULATIVE_METHOD=none SPECULATIVE_TOKENS=0 DECODE_CONTEXT_PARALLEL_SIZE="
  run_vllm_layout "pp4-nospec" 1 4 "$BASE_PROFILE" "SPECULATIVE_METHOD=none SPECULATIVE_TOKENS=0 DECODE_CONTEXT_PARALLEL_SIZE="
  run_vllm_layout "tp4pp1-dcp2-dflash" 4 1 "4xT10/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-4x262K-text-image.env" ""
else
  log "skipping vLLM layouts"
fi

# ---------- Strata ----------
if [[ "${RUN_STRATA:-1}" == 1 ]]; then
  log "starting Strata"
  if timeout 300 run-strata-qwen38 > "$OUT/strata-start.log" 2>&1; then
    : # wrapper returns after docker run -d
  else
    log "run-strata-qwen38 failed (see strata-start.log)"
  fi
  strata_ready=0
  for _ in $(seq 1 180); do
    if curl -fsS --max-time 5 http://127.0.0.1:8080/health >/dev/null 2>&1; then
      strata_ready=1
      break
    fi
    sleep 2
  done
  if (( strata_ready )); then
    log "strata healthy; running benchmark"
    python3 "$BENCH_DIR/strata_bench.py" --key-file "$KEY_FILE" --out "$OUT/strata.json" \
      > "$OUT/strata-bench.log" 2>&1 && log "strata_bench ok" || log "strata_bench FAILED"
    docker logs strata-qwen38 > "$OUT/strata-container.log" 2>&1 || true
  else
    log "strata did not become healthy; capturing logs"
    docker logs strata-qwen38 > "$OUT/strata-container.log" 2>&1 || true
  fi
  stop-strata-qwen38 >/dev/null 2>&1 || true
else
  log "skipping Strata"
fi

log "suite complete for $MODE_LABEL; output in $OUT"
