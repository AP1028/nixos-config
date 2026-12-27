#!/usr/bin/env bash
# Run Strata 3-profile deterministic output check for one driver mode.
set -uo pipefail
MODE_LABEL="${1:?mode label required}"
OUT="/home/tianyixia/models/bench-results/outputs-${MODE_LABEL}"
BENCH_DIR="/home/tianyixia/nvdriver-bench"
mkdir -p "$OUT"
log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$OUT/runner.log"; }
log "strata mode=$MODE_LABEL out=$OUT"
sudo -n systemctl stop model-control >/dev/null 2>&1 || true
stop-vllm-qwen4 >/dev/null 2>&1 || true
stop-strata-qwen38 >/dev/null 2>&1 || true
if ! timeout 600 run-strata-qwen38 > "$OUT/strata-start.log" 2>&1; then
  log "run-strata failed"; tail -5 "$OUT/strata-start.log" >> "$OUT/runner.log"; exit 0
fi
ready=0
for _ in $(seq 1 180); do
  if curl -fsS --max-time 5 http://127.0.0.1:8080/health >/dev/null 2>&1; then ready=1; break; fi
  sleep 2
done
if (( ready )); then
  log "strata healthy; running deterministic output check"
  if python3 "$BENCH_DIR/strata_output_check.py" --out "$OUT/strata.json" > "$OUT/strata-check.log" 2>&1; then
    log "strata output check OK"
  else
    log "strata output check FAILED"; tail -5 "$OUT/strata-check.log" >> "$OUT/runner.log"
  fi
  docker logs strata-qwen38 > "$OUT/strata-container.log" 2>&1 || true
else
  log "strata not healthy"
  docker logs strata-qwen38 > "$OUT/strata-container.log" 2>&1 || true
fi
stop-strata-qwen38 >/dev/null 2>&1 || true
log "strata done"
