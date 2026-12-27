#!/usr/bin/env bash
# Additional MoE scaling benchmark on the best matrix layout (TP4 PP1 DCP2 DFlash2)
# under the default nvdriver + PCIe P2P + gpu_unlock driver configuration.
set -uo pipefail
OUT=/home/tianyixia/models/bench-results/moe-scaling-tp4
BENCH_DIR=/home/tianyixia/nvdriver-bench
IMAGE=ghcr.io/weicj/vllm-2080ti-definitive:v0.3.7-post3
MODEL_DIR=/home/tianyixia/models/Qwen4-35B-A3B-NVFP4
HELPER=/nix/store/rc373a77nkqamrvz68dskk9c5lrp4nx9-vllm-2080ti-src-nvlink-p2p/tools/profile_request.py
mkdir -p "$OUT"
log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$OUT/runner.log"; }
log "moe scaling tp4 start"
sudo -n systemctl stop model-control >/dev/null 2>&1 || true
stop-vllm-qwen4 >/dev/null 2>&1 || true
stop-strata-qwen38 >/dev/null 2>&1 || true
bash "$BENCH_DIR/capture_driver_state.sh" "$OUT" 2>/dev/null || true
if ! timeout 1800 env \
    GPU_DEVICES=0,1,2,3 TP_SIZE=4 PP_SIZE=1 \
    PROFILE=4xT10/qwen4-35b-a3b/nvfp4/dflash2-fp8kv-4x262K-text-image.env \
    MAX_MODEL_LEN=8192 MAX_NUM_SEQS=10 \
    SERVED_NAME=qwen4-35b-a3b-moe-scaling PORT=9001 START_TIMEOUT=1800 \
    run-vllm-qwen4 > "$OUT/start.log" 2>&1; then
  log "vllm start failed"; tail -20 "$OUT/start.log" >> "$OUT/runner.log"; exit 1
fi
container=$(docker ps --format '{{.Names}}' | grep -v strata | head -1)
[ -n "$container" ] && docker logs "$container" > "$OUT/container.log" 2>&1 || true
curl -fsS --max-time 10 http://127.0.0.1:9001/health >/dev/null || { log "health failed"; exit 1; }
for c in 1 2 4 8 10; do
  log "concurrency=$c"
  if docker run --rm --network host \
      --user "$(id -u):$(id -g)" --workdir /tmp \
      --env HOME=/tmp --env HF_HOME=/tmp/hf \
      --env HF_HUB_OFFLINE=1 --env TRANSFORMERS_OFFLINE=1 \
      --mount "type=bind,source=$HELPER,target=/tmp/profile_request.py,readonly" \
      --mount "type=bind,source=$MODEL_DIR,target=$MODEL_DIR,readonly" \
      --mount "type=bind,source=$OUT,target=/out" \
      --entrypoint python3 "$IMAGE" /tmp/profile_request.py \
      --model-dir "$MODEL_DIR" --served-name qwen4-35b-a3b-moe-scaling \
      --base-url http://127.0.0.1:9001/v1 --endpoint completions \
      --prompt-tokens 4096 --gen-tokens 1024 --concurrency "$c" \
      --label "moe-tp4-c$c" --prompt-variant moe-tp4-c$c \
      --out "/out/moe.jsonl" --ignore-eos --repeat-text " 1 2 3 4" \
      --read-timeout 300 > "$OUT/run-c$c.log" 2>&1; then
    log "concurrency=$c ok"
  else
    log "concurrency=$c FAILED"; tail -5 "$OUT/run-c$c.log" >> "$OUT/runner.log" || true
  fi
done
stop-vllm-qwen4 >/dev/null 2>&1 || true
log "moe scaling tp4 done"
